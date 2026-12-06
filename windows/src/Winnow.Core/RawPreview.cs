using System.Buffers.Binary;

namespace Winnow.Core;

/// <summary>An embedded JPEG pulled out of a RAW file.</summary>
/// <param name="Jpeg">The JPEG bytes, ready for any decoder.</param>
/// <param name="Orientation">EXIF orientation of the photo (1–8); the JPEG's own pixels are not rotated.</param>
/// <param name="Width">Pixel width as stored.</param>
/// <param name="Height">Pixel height as stored.</param>
public sealed record PreviewData(byte[] Jpeg, int Orientation, int Width, int Height);

/// <summary>Pulls the full-size JPEG preview out of a RAW file without decoding the RAW itself.
/// Every modern RAW carries one; reading it is what makes culling instant (milliseconds per frame
/// instead of a full RAW development).
///
/// Strategy: (1) follow the file's own structure — TIFF IFDs for ARW/CR2/NEF/DNG/ORF/RW2/PEF, the header
/// for Fujifilm RAF — which touches only the first megabyte; (2) if that finds nothing big enough,
/// scan for JPEG streams (this is how CR3 and unusual layouts are handled). The largest decodable
/// JPEG wins; lossless-JPEG raw data is rejected.</summary>
public static class RawPreview
{
    private const int FirstWindow = 1 << 20;
    private const int ScanWindow = 8 << 20;
    private const long WholeFileLimit = 512L << 20;
    private const int EnoughPixels = 1000;                  // long edge at which a structural hit is good enough

    private sealed record Candidate(byte[] Bytes, int Width, int Height)
    {
        public long Area => (long)Width * Height;
    }

    public static PreviewData? Extract(string path)
    {
        try
        {
            using var fs = FileWindow.OpenStream(path);
            using var head = FileWindow.Read(fs, 0, FirstWindow);
            if (head.Length < 16) return null;

            int orientation = ExifReader.FromBuffer(head.Buffer, head.Length)?.Orientation ?? 1;

            Candidate? best = Structural(fs, head);
            if (best is null || Math.Max(best.Width, best.Height) < EnoughPixels)
            {
                var scanned = Scan(fs, head);
                if (scanned is not null && (best is null || scanned.Area > best.Area)) best = scanned;
            }
            return best is null ? null : new PreviewData(best.Bytes, orientation, best.Width, best.Height);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    // MARK: Structural lookup

    private static Candidate? Structural(FileStream fs, FileWindow head)
    {
        var hints = new List<(long Offset, long Length)>();

        if (TiffReader.TryOpen(head.Buffer, 0, head.Length) is { } tiff)
            CollectTiffHints(tiff, hints);
        else if (IsRaf(head.Buffer, head.Length))
        {
            long off = BinaryPrimitives.ReadUInt32BigEndian(head.Buffer.AsSpan(84, 4));
            long len = BinaryPrimitives.ReadUInt32BigEndian(head.Buffer.AsSpan(88, 4));
            hints.Add((off, len));
        }

        Candidate? best = null;
        foreach (var (offset, length) in hints)
        {
            if (length < 100 || length > (64 << 20) || offset < 0 || offset + length > head.FileLength) continue;
            var bytes = ReadRange(fs, head, offset, (int)length);
            if (bytes is null || bytes.Length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) continue;
            if (JpegScanner.Probe(bytes, 0, out var info) != JpegScanner.Status.Ok) continue;
            var exact = info.End == bytes.Length ? bytes : bytes[..info.End];
            var candidate = new Candidate(exact, info.Width, info.Height);
            if (best is null || candidate.Area > best.Area) best = candidate;
        }
        return best;
    }

    private static bool IsRaf(byte[] buf, int length)
    {
        const string magic = "FUJIFILMCCD-RAW";
        if (length < 100) return false;
        for (int i = 0; i < magic.Length; i++) if (buf[i] != (byte)magic[i]) return false;
        return true;
    }

    /// <summary>JPEG locations a TIFF container advertises: JPEGInterchangeFormat pairs (0x0201/0x0202),
    /// JPEG-compressed strips (compression 6/7), and Panasonic's JpgFromRaw (0x002E).</summary>
    private static void CollectTiffHints(TiffReader t, List<(long, long)> hints)
    {
        var seen = new HashSet<uint>();

        void Walk(uint offset, int depth)
        {
            while (offset != 0 && seen.Count < 24 && seen.Add(offset))
            {
                var entries = t.ReadIfd(offset, out var next);
                if (entries is null) return;

                uint? jpegOffset = null, jpegLength = null, stripOffset = null, stripLength = null;
                uint compression = 0;
                foreach (var e in entries)
                {
                    switch (e.Tag)
                    {
                        case 0x0103: compression = t.UInt(e) ?? 0; break;
                        case 0x0111: stripOffset = t.UInt(e); break;
                        case 0x0117: stripLength = t.UInt(e); break;
                        case 0x0201: jpegOffset = t.UInt(e); break;
                        case 0x0202: jpegLength = t.UInt(e); break;
                        case 0x002E when e.Rel >= 0: hints.Add((e.Rel, e.Count)); break;
                        case 0x014A when depth < 2:
                            for (int i = 0; i < Math.Min(e.Count, 8u); i++)
                                if (t.UInt(e, i) is { } sub) Walk(sub, depth + 1);
                            break;
                    }
                }
                if (jpegOffset is { } jo && jpegLength is { } jl && jl > 0) hints.Add((jo, jl));
                if (compression is 6 or 7 && stripOffset is { } so && stripLength is { } sl && sl > 0) hints.Add((so, sl));
                offset = next;
            }
        }

        Walk(t.FirstIfd, 0);
    }

    private static byte[]? ReadRange(FileStream fs, FileWindow head, long offset, int length)
    {
        var result = new byte[length];
        if (offset + length <= head.Length)
        {
            Buffer.BlockCopy(head.Buffer, (int)offset, result, 0, length);
            return result;
        }
        fs.Seek(offset, SeekOrigin.Begin);
        int read = 0;
        while (read < length)
        {
            int r = fs.Read(result, read, length - read);
            if (r <= 0) return null;
            read += r;
        }
        return result;
    }

    // MARK: Scan

    private static Candidate? Scan(FileStream fs, FileWindow head)
    {
        long fileLength = head.FileLength;

        Candidate? Run(FileWindow w, out bool truncated)
        {
            var found = JpegScanner.Scan(w.Buffer.AsSpan(0, w.Length), out truncated);
            if (found.Count == 0) return null;
            var top = found.OrderByDescending(f => f.Area).First();
            return new Candidate(w.Buffer.AsSpan(top.Start, top.Length).ToArray(), top.Width, top.Height);
        }

        Candidate? best;
        bool truncated;
        if (fileLength <= FirstWindow)
        {
            return Run(head, out _);
        }

        using (var window = FileWindow.Read(fs, 0, ScanWindow))
            best = Run(window, out truncated);

        if ((best is null || truncated) && fileLength > ScanWindow && fileLength <= WholeFileLimit)
        {
            using var whole = FileWindow.Read(fs, 0, (int)fileLength);
            var all = Run(whole, out _);
            if (all is not null && (best is null || all.Area > best.Area)) best = all;
        }
        return best;
    }
}
