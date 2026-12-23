using System.Buffers.Binary;
using System.Text;

namespace Winnow.Core;

/// <summary>Minimal TIFF/EXIF structure reader over an in-memory window of a file. It never throws on
/// garbage: anything that points outside the window reads as "not there".</summary>
internal sealed class TiffReader
{
    private readonly byte[] buf;

    /// <summary>Index in the buffer where the TIFF header ("II*\0" / "MM\0*") starts.</summary>
    public int Start { get; }
    /// <summary>Exclusive upper bound of valid bytes.</summary>
    public int End { get; }
    public bool Little { get; }

    /// <param name="Pos">Absolute buffer index of the value bytes, or -1 when they lie outside the window.</param>
    /// <param name="Rel">Offset relative to the TIFF header for out-of-line values (even if outside the window); -1 for inline values.</param>
    public readonly record struct Entry(ushort Tag, ushort Type, uint Count, int Pos, long Rel);

    private TiffReader(byte[] buf, int start, int end, bool little)
    {
        this.buf = buf; Start = start; End = end; Little = little;
    }

    public static TiffReader? TryOpen(byte[] buf, int start, int end)
    {
        end = Math.Min(end, buf.Length);
        if (start < 0 || end - start < 8) return null;
        bool little = buf[start] == (byte)'I' && buf[start + 1] == (byte)'I';
        bool big = buf[start] == (byte)'M' && buf[start + 1] == (byte)'M';
        if (!little && !big) return null;
        return new TiffReader(buf, start, end, little);
    }

    public ushort U16(int pos) => Little
        ? BinaryPrimitives.ReadUInt16LittleEndian(buf.AsSpan(pos, 2))
        : BinaryPrimitives.ReadUInt16BigEndian(buf.AsSpan(pos, 2));

    public uint U32(int pos) => Little
        ? BinaryPrimitives.ReadUInt32LittleEndian(buf.AsSpan(pos, 4))
        : BinaryPrimitives.ReadUInt32BigEndian(buf.AsSpan(pos, 4));

    public uint FirstIfd => U32(Start + 4);

    private static int TypeSize(ushort type) => type switch
    {
        1 or 2 or 6 or 7 => 1,
        3 or 8 => 2,
        4 or 9 or 11 or 13 => 4,
        5 or 10 or 12 or 16 or 17 or 18 => 8,
        _ => 1,
    };

    /// <summary>Entries of the IFD at <paramref name="offset"/> (relative to the TIFF header), or null if it isn't readable.</summary>
    public List<Entry>? ReadIfd(uint offset, out uint next)
    {
        next = 0;
        long abs = (long)Start + offset;
        if (offset < 8 || abs + 2 > End) return null;
        int n = U16((int)abs);
        if (n == 0 || n > 512 || abs + 2 + n * 12L > End) return null;

        var list = new List<Entry>(n);
        for (int i = 0; i < n; i++)
        {
            int e = (int)abs + 2 + i * 12;
            ushort tag = U16(e), type = U16(e + 2);
            uint count = U32(e + 4);
            long size = (long)TypeSize(type) * count;
            if (size <= 4)
            {
                list.Add(new Entry(tag, type, count, e + 8, -1));
            }
            else
            {
                uint rel = U32(e + 8);
                long p = (long)Start + rel;
                list.Add(new Entry(tag, type, count, p + size <= End ? (int)p : -1, rel));
            }
        }
        int nextPos = (int)abs + 2 + n * 12;
        if (nextPos + 4 <= End) next = U32(nextPos);
        return list;
    }

    /// <summary>The value bytes as stored, or null when they lie outside the window or are longer than <paramref name="limit"/>.</summary>
    public byte[]? Bytes(Entry e, int limit)
    {
        long size = (long)TypeSize(e.Type) * e.Count;
        return e.Pos < 0 || size > limit || e.Pos + size > End ? null : buf.AsSpan(e.Pos, (int)size).ToArray();
    }

    public uint? UInt(Entry e, int index = 0)
    {
        if (e.Pos < 0 || index < 0 || index >= e.Count) return null;
        switch (e.Type)
        {
            case 3: { int p = e.Pos + index * 2; return p + 2 <= End ? U16(p) : null; }
            case 4: case 13: { int p = e.Pos + index * 4; return p + 4 <= End ? U32(p) : null; }
            case 1: case 7: { int p = e.Pos + index; return p < End ? buf[p] : null; }
            default: return null;
        }
    }

    public double? Rational(Entry e, int index = 0)
    {
        if (e.Pos < 0 || index < 0 || index >= e.Count) return null;
        if (e.Type == 5)
        {
            int p = e.Pos + index * 8;
            if (p + 8 > End) return null;
            uint n = U32(p), d = U32(p + 4);
            return d == 0 ? null : (double)n / d;
        }
        if (e.Type == 10)
        {
            int p = e.Pos + index * 8;
            if (p + 8 > End) return null;
            int n = unchecked((int)U32(p)), d = unchecked((int)U32(p + 4));
            return d == 0 ? null : (double)n / d;
        }
        var u = UInt(e, index);
        return u is { } v ? v : null;
    }

    public string? Ascii(Entry e)
    {
        if (e.Pos < 0 || (e.Type != 2 && e.Type != 1 && e.Type != 7)) return null;
        int len = (int)Math.Min((long)e.Count, End - e.Pos);
        if (len <= 0) return null;
        var span = buf.AsSpan(e.Pos, len);
        int z = span.IndexOf((byte)0);
        if (z >= 0) span = span[..z];
        var text = Encoding.UTF8.GetString(span).Trim();
        return text.Length == 0 ? null : text;
    }
}
