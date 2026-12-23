using System.Buffers.Binary;

namespace Winnow.Core;

/// <summary>Finds and measures JPEG streams inside other files (the preview every RAW carries).
/// Pure byte-walking — no decoder involved — so it's fast and works the same on every platform.</summary>
internal static class JpegScanner
{
    internal readonly record struct Info(int Start, int End, int Width, int Height)
    {
        public int Length => End - Start;
        public long Area => (long)Width * Height;
    }

    internal enum Status { Ok, Invalid, Truncated }

    private static readonly byte[] Signature = { 0xFF, 0xD8, 0xFF };

    /// <summary>A color profile is really inside this JPEG. Windows makes one up (sRGB) for an Adobe RGB photo that only
    /// says so in its EXIF, so its answer can't be trusted.</summary>
    internal static bool HasColorProfile(ReadOnlySpan<byte> b)
    {
        int p = 2;
        while (p + 4 <= b.Length && b[p] == 0xFF)
        {
            byte m = b[p + 1];
            if (m == 0xFF) { p++; continue; }
            if (m is 0xDA or 0xD9) return false;                    // the picture itself: profiles come before it
            int len = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p + 2, 2));
            if (len < 2) return false;
            if (m == 0xE2 && b.Slice(p + 4).StartsWith("ICC_PROFILE\0"u8)) return true;
            p += 2 + len;
        }
        return false;
    }

    /// <summary>Walks the JPEG that starts at <paramref name="start"/> (an FF D8) marker by marker until its EOI.
    /// Only baseline / extended / progressive Huffman JPEGs count: the lossless-JPEG (SOF3…) blocks that hold
    /// compressed RAW data on Canon and DNG files are rejected, as are arithmetic-coded streams.</summary>
    internal static Status Probe(ReadOnlySpan<byte> b, int start, out Info info)
    {
        int p = start + 2;
        return Walk(b, start, ref p, out info);
    }

    /// <summary><paramref name="p"/> is left where the walk ended, so <see cref="Scan"/> can tell when a file is
    /// wasting its time.</summary>
    private static Status Walk(ReadOnlySpan<byte> b, int start, ref int p, out Info info)
    {
        info = default;
        int width = 0, height = 0;
        bool sawSof = false, sawSos = false;

        while (true)
        {
            if (p + 2 > b.Length) return Status.Truncated;
            if (b[p] != 0xFF) return Status.Invalid;
            while (p + 1 < b.Length && b[p + 1] == 0xFF) p++;          // fill bytes
            if (p + 2 > b.Length) return Status.Truncated;
            byte m = b[p + 1];
            p += 2;

            if (m == 0xD9)                                              // EOI
            {
                if (!sawSos || width == 0 || height == 0) return Status.Invalid;
                info = new Info(start, p, width, height);
                return Status.Ok;
            }
            if (m == 0xD8) return Status.Invalid;                       // another JPEG starts: this one never ended
            if (m == 0x00 || m == 0x01 || (m >= 0xD0 && m <= 0xD7)) continue;   // standalone markers

            if (p + 2 > b.Length) return Status.Truncated;
            int len = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p, 2));
            if (len < 2) return Status.Invalid;
            if (p + len > b.Length) return Status.Truncated;

            if (m is 0xC0 or 0xC1 or 0xC2)
            {
                if (len < 8) return Status.Invalid;
                height = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p + 3, 2));
                width = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p + 5, 2));
                sawSof = true;
            }
            else if (m is 0xC3 or 0xC5 or 0xC6 or 0xC7 or 0xC9 or 0xCA or 0xCB or 0xCD or 0xCE or 0xCF)
            {
                return Status.Invalid;
            }
            p += len;

            if (m == 0xDA)                                              // SOS: entropy-coded data follows
            {
                if (!sawSof) return Status.Invalid;
                sawSos = true;
                while (true)
                {
                    int idx = b.Slice(p).IndexOf((byte)0xFF);
                    if (idx < 0) { p = b.Length; return Status.Truncated; }
                    p += idx;
                    if (p + 1 >= b.Length) return Status.Truncated;
                    byte n = b[p + 1];
                    if (n == 0x00 || (n >= 0xD0 && n <= 0xD7)) { p += 2; continue; }   // stuffed byte / restart
                    if (n == 0xFF) { p += 1; continue; }                                 // fill
                    break;                                                               // a real marker
                }
            }
        }
    }

    /// <summary>Every complete, decodable JPEG in <paramref name="b"/>. Streams nested inside an accepted one
    /// (EXIF thumbnails) are skipped. <paramref name="truncated"/> is set when a stream ran off the end of the window.</summary>
    internal static List<Info> Scan(ReadOnlySpan<byte> b, out bool truncated)
    {
        truncated = false;
        var found = new List<Info>();
        int pos = 0;
        // A damaged or hostile file can hold millions of false starts that each lead to the end. Real files stay far
        // below this limit, and giving up only means no quick preview.
        long budget = b.Length * 16L;
        while (pos + 3 <= b.Length && budget > 0)
        {
            int idx = b.Slice(pos).IndexOf(Signature);
            if (idx < 0) break;
            int s = pos + idx;
            int reached = s + 2;
            var status = Walk(b, s, ref reached, out var info);
            budget -= reached - s;
            if (status == Status.Ok) { found.Add(info); pos = info.End; }
            else
            {
                if (status == Status.Truncated) truncated = true;
                pos = s + 2;            // not 3: in FF D8 FF D8 FF the next start begins at this one's last byte
            }
        }
        return found;
    }

    /// <summary>Locates the EXIF TIFF block of a JPEG (APP1 "Exif\0\0"). Returns buffer indices [start, end).</summary>
    internal static (int Start, int End)? FindExif(ReadOnlySpan<byte> b, int soi = 0)
    {
        if (soi + 4 > b.Length || b[soi] != 0xFF || b[soi + 1] != 0xD8) return null;
        int p = soi + 2;
        while (p + 4 <= b.Length)
        {
            if (b[p] != 0xFF) return null;
            byte m = b[p + 1];
            if (m == 0xFF) { p++; continue; }
            if (m == 0xD8 || m == 0x01 || (m >= 0xD0 && m <= 0xD7)) { p += 2; continue; }
            if (m == 0xDA || m == 0xD9) return null;
            int len = BinaryPrimitives.ReadUInt16BigEndian(b.Slice(p + 2, 2));
            if (len < 2) return null;
            if (m == 0xE1 && len >= 8 && p + 4 + 6 <= b.Length &&
                b[p + 4] == (byte)'E' && b[p + 5] == (byte)'x' && b[p + 6] == (byte)'i' && b[p + 7] == (byte)'f' &&
                b[p + 8] == 0 && b[p + 9] == 0)
            {
                return (p + 10, Math.Min(p + 2 + len, b.Length));
            }
            p += 2 + len;
        }
        return null;
    }
}
