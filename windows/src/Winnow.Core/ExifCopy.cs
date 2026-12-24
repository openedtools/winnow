using System.Buffers.Binary;
using System.Text;

namespace Winnow.Core;

/// <summary>The capture details of a photo (camera, lens, exposure, time, place, copyright), lifted out of its own
/// EXIF and written into a JPEG made from it. The values are copied byte for byte. Left out on purpose: the maker note
/// and the little thumbnail (both describe the original file), and the old size and rotation, which no longer hold.</summary>
internal sealed class ExifCopy
{
    private const int FirstWindow = 1 << 20, BigWindow = 8 << 20;
    private const int LongestValue = 4096, LongestBlock = 65_000;       // a JPEG segment holds 65,533 bytes

    private sealed record Value(ushort Tag, ushort Type, uint Count, byte[] Data);

    private static readonly HashSet<ushort> MainTags = new()
    {
        0x010E, 0x010F, 0x0110, 0x0131, 0x0132, 0x013B, 0x8298,         // description, make, model, software, time, artist, copyright
    };

    private static readonly HashSet<ushort> ExifTags = new()
    {
        0x829A, 0x829D, 0x8822, 0x8824, 0x8827, 0x8830, 0x8831, 0x8832, 0x8833,                     // exposure, ISO
        0x9000, 0x9003, 0x9004, 0x9010, 0x9011, 0x9012, 0x9290, 0x9291, 0x9292,                     // times and time zones
        0x9201, 0x9202, 0x9203, 0x9204, 0x9205, 0x9206, 0x9207, 0x9208, 0x9209, 0x920A,             // shutter to focal length
        0xA20E, 0xA20F, 0xA210, 0xA217, 0xA300, 0xA301, 0xA401, 0xA402, 0xA403, 0xA404, 0xA405, 0xA406,
        0xA407, 0xA408, 0xA409, 0xA40A, 0xA40C, 0xA430, 0xA431, 0xA432, 0xA433, 0xA434, 0xA435,     // owner, body, lens
    };

    private readonly bool little;
    private readonly SortedDictionary<ushort, Value> main = new(), exif = new(), gps = new();

    /// <summary>The camera was set to Adobe RGB. Cameras say so here instead of embedding a color profile.</summary>
    public bool AdobeRgb { get; private set; }

    private bool IsEmpty => main.Count == 0 && exif.Count == 0 && gps.Count == 0;

    private ExifCopy(bool little) => this.little = little;

    // MARK: Reading

    public static ExifCopy? FromFile(string path)
    {
        try
        {
            using var fs = FileWindow.OpenStream(path);
            using (var head = FileWindow.Read(fs, 0, FirstWindow))
            {
                var found = From(head.Buffer, head.Length);
                if (found is not null || head.FileLength <= head.Length) return found;
            }
            using var big = FileWindow.Read(fs, 0, BigWindow);
            return From(big.Buffer, big.Length);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>Null when <paramref name="buf"/> holds no capture details.</summary>
    public static ExifCopy? From(byte[] buf, int length)
    {
        if (length < 16) return null;
        ExifCopy? copy = null;
        if (TiffReader.TryOpen(buf, 0, length) is { } tiff)
        {
            copy = new ExifCopy(tiff.Little);
            copy.TakeMain(tiff);
        }
        else if (ExifReader.JpegStart(buf, length) is { } soi)
        {
            if (JpegScanner.FindExif(buf.AsSpan(0, length), soi) is { } range && TiffReader.TryOpen(buf, range.Start, range.End) is { } inner)
            {
                copy = new ExifCopy(inner.Little);
                copy.TakeMain(inner);
            }
        }
        else if (ExifReader.FindBox(buf, length, "CMT1") is { } box && TiffReader.TryOpen(buf, box.Start, box.End) is { } cmt1)
        {
            // Canon CR3 keeps the camera, exposure and place in a small TIFF each.
            copy = new ExifCopy(cmt1.Little);
            copy.TakeMain(cmt1);
            TiffReader? Part(string name) =>
                ExifReader.FindBox(buf, length, name) is { } b && TiffReader.TryOpen(buf, b.Start, b.End) is { } t && t.Little == cmt1.Little ? t : null;
            if (Part("CMT2") is { } cmt2) copy.TakeExif(cmt2, cmt2.FirstIfd);
            if (Part("CMT4") is { } cmt4) Take(cmt4, cmt4.FirstIfd, tag => tag <= 0x1F, copy.gps);
        }
        else if (HeifExif(buf, length) is { } heif)
        {
            copy = new ExifCopy(heif.Little);
            copy.TakeMain(heif);
        }
        return copy is null || copy.IsEmpty && !copy.AdobeRgb ? null : copy;
    }

    /// <summary>HEIC and HEIF keep the same details as a JPEG, right after the letters "Exif" and two zeros.</summary>
    private static TiffReader? HeifExif(byte[] buf, int length)
    {
        if (!buf.AsSpan(4, 4).SequenceEqual("ftyp"u8)) return null;
        var mark = "Exif\0\0"u8;
        for (int from = 8; from < length - mark.Length;)
        {
            int i = buf.AsSpan(from, length - from).IndexOf(mark);
            if (i < 0) return null;
            from += i + mark.Length;
            if (TiffReader.TryOpen(buf, from, length) is { } tiff && tiff.ReadIfd(tiff.FirstIfd, out _) is { Count: > 0 }) return tiff;
        }
        return null;
    }

    private void TakeMain(TiffReader t)
    {
        foreach (var e in Take(t, t.FirstIfd, MainTags.Contains, main))
        {
            if (e.Tag == 0x8769 && t.UInt(e) is { } exifIfd) TakeExif(t, exifIfd);
            if (e.Tag == 0x8825 && t.UInt(e) is { } gpsIfd) Take(t, gpsIfd, tag => tag <= 0x1F, gps);
        }
    }

    private void TakeExif(TiffReader t, uint ifd)
    {
        foreach (var e in Take(t, ifd, ExifTags.Contains, exif))
        {
            if (e.Tag == 0xA001 && t.UInt(e) == 2) AdobeRgb = true;
            // "R03" is how the camera file standard spells Adobe RGB.
            if (e.Tag == 0xA005 && t.UInt(e) is { } interop && t.ReadIfd(interop, out _) is { } entries)
                foreach (var i in entries) if (i.Tag == 0x0001 && t.Ascii(i) == "R03") AdobeRgb = true;
        }
    }

    private static List<TiffReader.Entry> Take(TiffReader t, uint ifd, Func<ushort, bool> wanted, SortedDictionary<ushort, Value> into)
    {
        var entries = t.ReadIfd(ifd, out _) ?? new();
        foreach (var e in entries)
            if (wanted(e.Tag) && e.Count > 0 && t.Bytes(e, LongestValue) is { } data)
                into.TryAdd(e.Tag, new Value(e.Tag, e.Type, e.Count, data));
        return entries;
    }

    // MARK: Writing

    /// <summary><paramref name="jpeg"/> with the capture details added, marked upright and sRGB. With no
    /// <paramref name="details"/> it still says which way is up and what its colors are.</summary>
    public static byte[] AddTo(byte[] jpeg, ExifCopy? details, int width, int height)
    {
        var block = (details ?? new ExifCopy(little: true)).Build(width, height);
        if (block.Length > LongestBlock) block = new ExifCopy(little: true).Build(width, height);

        // After the JFIF header when there is one: it has to come first.
        int at = 2;
        if (jpeg.Length > 6 && jpeg[2] == 0xFF && jpeg[3] == 0xE0)
            at = Math.Min(jpeg.Length, 4 + BinaryPrimitives.ReadUInt16BigEndian(jpeg.AsSpan(4, 2)));

        var name = "Exif\0\0"u8;
        var made = new byte[jpeg.Length + 4 + name.Length + block.Length];
        jpeg.AsSpan(0, at).CopyTo(made);
        made[at] = 0xFF; made[at + 1] = 0xE1;
        BinaryPrimitives.WriteUInt16BigEndian(made.AsSpan(at + 2), (ushort)(2 + name.Length + block.Length));
        name.CopyTo(made.AsSpan(at + 4));
        block.CopyTo(made.AsSpan(at + 4 + name.Length));
        jpeg.AsSpan(at).CopyTo(made.AsSpan(at + 4 + name.Length + block.Length));
        return made;
    }

    private byte[] Build(int width, int height)
    {
        var first = new SortedDictionary<ushort, Value>(main) { [0x0112] = Short(0x0112, 1) };          // upright
        var second = new SortedDictionary<ushort, Value>(exif)
        {
            [0xA001] = Short(0xA001, 1),                                                                // sRGB
            [0xA002] = Long(0xA002, (uint)width),
            [0xA003] = Long(0xA003, (uint)height),
        };
        second.TryAdd((ushort)0x9000, new Value(0x9000, 7, 4, Encoding.ASCII.GetBytes("0232")));

        static int Size(SortedDictionary<ushort, Value> ifd) => 2 + 12 * ifd.Count + 4;
        first[0x8769] = Long(0x8769, 0);                                                                // placeholders, for the size
        if (gps.Count > 0) first[0x8825] = Long(0x8825, 0);
        int exifAt = 8 + Size(first), gpsAt = exifAt + Size(second);
        first[0x8769] = Long(0x8769, (uint)exifAt);
        if (gps.Count > 0) first[0x8825] = Long(0x8825, (uint)gpsAt);

        int valuesAt = gps.Count > 0 ? gpsAt + Size(gps) : gpsAt;
        var ifds = new MemoryStream();
        var values = new MemoryStream();
        ifds.Write(little ? "II"u8 : "MM"u8);
        ifds.Write(U16(42));
        ifds.Write(U32(8));
        foreach (var ifd in gps.Count > 0 ? new[] { first, second, gps } : new[] { first, second })
        {
            ifds.Write(U16((ushort)ifd.Count));
            foreach (var v in ifd.Values)
            {
                ifds.Write(U16(v.Tag));
                ifds.Write(U16(v.Type));
                ifds.Write(U32(v.Count));
                if (v.Data.Length <= 4)
                {
                    ifds.Write(v.Data);
                    ifds.Write(new byte[4 - v.Data.Length]);
                    continue;
                }
                ifds.Write(U32((uint)(valuesAt + values.Length)));
                values.Write(v.Data);
                if (values.Length % 2 == 1) values.WriteByte(0);
            }
            ifds.Write(U32(0));
        }
        values.WriteTo(ifds);
        return ifds.ToArray();
    }

    private Value Short(ushort tag, ushort value) => new(tag, 3, 1, U16(value));
    private Value Long(ushort tag, uint value) => new(tag, 4, 1, U32(value));

    private byte[] U16(ushort v)
    {
        var b = new byte[2];
        if (little) BinaryPrimitives.WriteUInt16LittleEndian(b, v); else BinaryPrimitives.WriteUInt16BigEndian(b, v);
        return b;
    }

    private byte[] U32(uint v)
    {
        var b = new byte[4];
        if (little) BinaryPrimitives.WriteUInt32LittleEndian(b, v); else BinaryPrimitives.WriteUInt32BigEndian(b, v);
        return b;
    }
}
