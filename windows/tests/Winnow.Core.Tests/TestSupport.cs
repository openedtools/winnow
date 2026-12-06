using System.Buffers.Binary;
using System.Text;
using Winnow.Core;

namespace Winnow.Core.Tests;

/// <summary>Each test gets its own scratch directory (and its own label database), removed afterwards.
/// Nothing here ever touches the user's real %APPDATA%\Winnow.</summary>
public abstract class TempDirTests : IDisposable
{
    protected readonly string Dir;
    private readonly string marksDir;

    protected TempDirTests()
    {
        var id = Guid.NewGuid().ToString("N");
        Dir = Path.Combine(Path.GetTempPath(), "winnow-" + id);
        marksDir = Path.Combine(Path.GetTempPath(), "winnow-marks-" + id);
        Directory.CreateDirectory(Dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(Dir, true); } catch { }
        try { Directory.Delete(marksDir, true); } catch { }
        GC.SuppressFinalize(this);
    }

    protected MarkStore NewMarkStore() => new(marksDir);

    protected string Touch(string name, int bytes = 16, string? folder = null)
    {
        var path = Path.Combine(folder ?? Dir, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, Enumerable.Repeat((byte)0x41, bytes).ToArray());
        return path;
    }

    protected string WriteText(string name, string text)
    {
        var path = Path.Combine(Dir, name);
        File.WriteAllText(path, text);
        return path;
    }

    protected Photo MakePhoto(int id, string name = "", ColorLabel? label = null, int rating = 0, bool rejected = false)
    {
        var n = name.Length == 0 ? $"IMG_{id:0000}.ARW" : name;
        return new Photo
        {
            Id = id,
            Path = Path.Combine(Dir, n),
            FileSize = 100,
            Modified = DateTimeOffset.FromUnixTimeSeconds(1_000_000 + id).UtcDateTime,
            IsRaw = true,
            Label = label,
            Rating = rating,
            Rejected = rejected,
        };
    }

    /// <summary>A photo backed by real files, so deleting and copying can be exercised for real (in temp dirs only).</summary>
    protected Photo RealPhoto(int id, bool jpeg = false, bool sidecar = false, ColorLabel? label = null, int rating = 0, string? folder = null)
    {
        var name = $"IMG_{id:0000}.ARW";
        var path = Touch(name, 1000 + id, folder);
        var p = new Photo
        {
            Id = id,
            Path = path,
            FileSize = 1000 + id,
            Modified = DateTimeOffset.FromUnixTimeSeconds(1_000_000 + id).UtcDateTime,
            IsRaw = true,
            Companions = jpeg ? new List<string> { Touch($"IMG_{id:0000}.JPG", 50, folder) } : new(),
            Label = label,
            Rating = rating,
        };
        if (sidecar)
        {
            var xmp = XmpSidecar.PathFor(path);
            XmpSidecar.Write(xmp, ColorLabel.Red, 0, false);
            p.Sidecar = xmp;
        }
        return p;
    }

    protected sealed class TestLibrary
    {
        public required Library Lib { get; init; }
        public required MemorySettings Settings { get; init; }
        public required MarkStore Marks { get; init; }
        public required SidecarWriter Sidecars { get; init; }
    }

    protected TestLibrary NewLibrary(IEnumerable<Photo>? photos = null, bool advance = false, bool sidecars = false)
    {
        var settings = new MemorySettings { AdvanceAfterLabel = advance, WriteSidecars = sidecars };
        var marks = NewMarkStore();
        var writer = new SidecarWriter();
        var lib = new Library(settings, marks, writer);
        if (photos is not null) lib.Load(photos.ToList());
        return new TestLibrary { Lib = lib, Settings = settings, Marks = marks, Sidecars = writer };
    }

    protected TestLibrary NewLibrary(int count, bool advance = false, bool sidecars = false) =>
        NewLibrary(Enumerable.Range(0, count).Select(i => MakePhoto(i)), advance, sidecars);

    protected static List<int> Sorted(IEnumerable<int> ids) => ids.OrderBy(i => i).ToList();
}

/// <summary>Byte-level fixtures: tiny fake JPEGs (structurally valid, not decodable) and a little-endian TIFF writer.</summary>
internal static class Fake
{
    private static void BE16(Stream s, int v) { s.WriteByte((byte)(v >> 8)); s.WriteByte((byte)v); }

    /// <summary>A JPEG that is structurally valid for Winnow's marker walker: SOI, optional EXIF APP1, JFIF, SOF, SOS,
    /// entropy data with byte stuffing and a restart marker, EOI.</summary>
    public static byte[] Jpeg(int width, int height, bool lossless = false, byte[]? exifTiff = null, int entropyPadding = 0)
    {
        var ms = new MemoryStream();
        ms.Write(new byte[] { 0xFF, 0xD8 });
        if (exifTiff is not null)
        {
            var payload = Encoding.ASCII.GetBytes("Exif\0\0").Concat(exifTiff).ToArray();
            ms.Write(new byte[] { 0xFF, 0xE1 });
            BE16(ms, payload.Length + 2);
            ms.Write(payload);
        }
        ms.Write(new byte[] { 0xFF, 0xE0, 0x00, 0x10, (byte)'J', (byte)'F', (byte)'I', (byte)'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0 });
        ms.Write(new byte[] { 0xFF, lossless ? (byte)0xC3 : (byte)0xC0, 0x00, 0x11, 0x08 });
        BE16(ms, height); BE16(ms, width);
        ms.Write(new byte[] { 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01 });
        ms.Write(new byte[] { 0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3F, 0x00 });
        ms.Write(new byte[] { 0x12, 0x34, 0xFF, 0x00, 0x56, 0xFF, 0xD0, 0x78, 0x9A });
        if (entropyPadding > 0) ms.Write(Enumerable.Repeat((byte)0x55, entropyPadding).ToArray());
        ms.Write(new byte[] { 0xFF, 0xD9 });
        return ms.ToArray();
    }

    public static byte[] Junk(int count, byte value = 0x37) => Enumerable.Repeat(value, count).ToArray();

    /// <summary>A Fujifilm RAF: 160-byte header whose fields at 84/88 give the embedded JPEG's offset and length.</summary>
    public static byte[] RafFile(byte[] jpeg)
    {
        var header = new byte[160];
        Encoding.ASCII.GetBytes("FUJIFILMCCD-RAW 0201FF129503").CopyTo(header, 0);
        BinaryPrimitives.WriteUInt32BigEndian(header.AsSpan(84), 160);
        BinaryPrimitives.WriteUInt32BigEndian(header.AsSpan(88), (uint)jpeg.Length);
        return Concat(header, jpeg, Junk(3000));
    }

    private static byte[] Box(string name, byte[] payload)
    {
        var box = new byte[8 + payload.Length];
        BinaryPrimitives.WriteUInt32BigEndian(box, (uint)box.Length);
        Encoding.ASCII.GetBytes(name).CopyTo(box, 4);
        payload.CopyTo(box, 8);
        return box;
    }

    /// <summary>A Canon CR3 skeleton: ftyp, CMT1 (IFD0 TIFF), CMT2 (EXIF IFD TIFF), PRVW (preview JPEG), mdat.</summary>
    public static byte[] Cr3File(byte[] cmt1, byte[] cmt2, byte[] previewJpeg) => Concat(
        Box("ftyp", Concat(Encoding.ASCII.GetBytes("crx "), new byte[4], Encoding.ASCII.GetBytes("crx isom"))),
        Box("CMT1", cmt1), Box("CMT2", cmt2), Box("PRVW", Concat(new byte[8], previewJpeg)), Box("mdat", Junk(4000)));

    public static byte[] Concat(params byte[][] parts) => parts.SelectMany(p => p).ToArray();

    // MARK: TIFF writer (little-endian)

    public sealed record E(ushort Tag, ushort Type, uint Count, byte[] Data)
    {
        public static E Short(ushort tag, params ushort[] v)
        {
            var d = new byte[v.Length * 2];
            for (int i = 0; i < v.Length; i++) BinaryPrimitives.WriteUInt16LittleEndian(d.AsSpan(i * 2), v[i]);
            return new E(tag, 3, (uint)v.Length, d);
        }

        public static E Long(ushort tag, params uint[] v)
        {
            var d = new byte[v.Length * 4];
            for (int i = 0; i < v.Length; i++) BinaryPrimitives.WriteUInt32LittleEndian(d.AsSpan(i * 4), v[i]);
            return new E(tag, 4, (uint)v.Length, d);
        }

        public static E Ascii(ushort tag, string text)
        {
            var d = Encoding.ASCII.GetBytes(text + "\0");
            return new E(tag, 2, (uint)d.Length, d);
        }

        public static E Rational(ushort tag, uint numerator, uint denominator)
        {
            var d = new byte[8];
            BinaryPrimitives.WriteUInt32LittleEndian(d.AsSpan(0), numerator);
            BinaryPrimitives.WriteUInt32LittleEndian(d.AsSpan(4), denominator);
            return new E(tag, 5, 1, d);
        }

        public static E SRational(ushort tag, int numerator, int denominator)
        {
            var d = new byte[8];
            BinaryPrimitives.WriteInt32LittleEndian(d.AsSpan(0), numerator);
            BinaryPrimitives.WriteInt32LittleEndian(d.AsSpan(4), denominator);
            return new E(tag, 10, 1, d);
        }
    }

    /// <summary>Lays out: header, IFD0 (+ExifIFD pointer, + preview pointer), ExifIFD, IFD1 (thumbnail), out-of-line values,
    /// preview JPEG, thumbnail JPEG, then <paramref name="trailing"/> (stand-in for the raw sensor data).</summary>
    public static byte[] Tiff(IEnumerable<E> ifd0, IEnumerable<E>? exif = null, byte[]? preview = null, byte[]? thumbnail = null, byte[]? trailing = null)
    {
        var zero = new E[0];
        var e0 = ifd0.ToList();
        var ex = (exif ?? zero).ToList();
        var e1 = new List<E>();

        if (ex.Count > 0) e0.Add(E.Long(0x8769, 0));
        if (preview is not null) { e0.Add(E.Long(0x0201, 0)); e0.Add(E.Long(0x0202, (uint)preview.Length)); }
        if (thumbnail is not null) { e1.Add(E.Short(0x0103, 6)); e1.Add(E.Long(0x0201, 0)); e1.Add(E.Long(0x0202, (uint)thumbnail.Length)); }
        e0 = e0.OrderBy(e => e.Tag).ToList();
        ex = ex.OrderBy(e => e.Tag).ToList();
        e1 = e1.OrderBy(e => e.Tag).ToList();

        static int IfdSize(List<E> l) => l.Count == 0 ? 0 : 2 + 12 * l.Count + 4;
        int ifd0Off = 8;
        int exifOff = ifd0Off + IfdSize(e0);
        int ifd1Off = exifOff + IfdSize(ex);
        int blobStart = ifd1Off + IfdSize(e1);

        // out-of-line values
        var blobOffsets = new Dictionary<E, int>();
        int cursor = blobStart;
        foreach (var e in e0.Concat(ex).Concat(e1))
            if (e.Data.Length > 4) { blobOffsets[e] = cursor; cursor += e.Data.Length + (e.Data.Length & 1); }
        int previewOff = cursor; cursor += preview?.Length ?? 0;
        int thumbOff = cursor; cursor += thumbnail?.Length ?? 0;
        int total = cursor + (trailing?.Length ?? 0);

        var file = new byte[total];
        file[0] = (byte)'I'; file[1] = (byte)'I'; file[2] = 42; file[3] = 0;
        BinaryPrimitives.WriteUInt32LittleEndian(file.AsSpan(4), (uint)ifd0Off);

        void WriteIfd(int at, List<E> entries, int next)
        {
            if (entries.Count == 0) return;
            BinaryPrimitives.WriteUInt16LittleEndian(file.AsSpan(at), (ushort)entries.Count);
            for (int i = 0; i < entries.Count; i++)
            {
                var e = entries[i];
                int p = at + 2 + i * 12;
                BinaryPrimitives.WriteUInt16LittleEndian(file.AsSpan(p), e.Tag);
                BinaryPrimitives.WriteUInt16LittleEndian(file.AsSpan(p + 2), e.Type);
                BinaryPrimitives.WriteUInt32LittleEndian(file.AsSpan(p + 4), e.Count);
                var data = e.Data;
                // pointer entries are patched with their real offsets
                if (e.Tag == 0x8769 && entries == e0) data = BitConverter.GetBytes((uint)exifOff);
                else if (e.Tag == 0x0201) data = BitConverter.GetBytes((uint)(entries == e0 ? previewOff : thumbOff));
                if (data.Length <= 4) data.CopyTo(file.AsSpan(p + 8));
                else
                {
                    BinaryPrimitives.WriteUInt32LittleEndian(file.AsSpan(p + 8), (uint)blobOffsets[e]);
                    data.CopyTo(file.AsSpan(blobOffsets[e]));
                }
            }
            BinaryPrimitives.WriteUInt32LittleEndian(file.AsSpan(at + 2 + entries.Count * 12), (uint)next);
        }

        WriteIfd(ifd0Off, e0, e1.Count > 0 ? ifd1Off : 0);
        WriteIfd(exifOff, ex, 0);
        WriteIfd(ifd1Off, e1, 0);
        preview?.CopyTo(file.AsSpan(previewOff));
        thumbnail?.CopyTo(file.AsSpan(thumbOff));
        trailing?.CopyTo(file.AsSpan(cursor));
        return file;
    }

    /// <summary>The IFD0 entries every camera RAW has.</summary>
    public static List<E> CameraIfd0(string make = "SONY", string model = "ILCE-7M2", int orientation = 1, string date = "2026:10:11 05:51:25") => new()
    {
        E.Ascii(0x010F, make), E.Ascii(0x0110, model), E.Short(0x0112, (ushort)orientation), E.Ascii(0x0132, date),
    };

    public static List<E> CameraExif(int width = 6000, int height = 4000) => new()
    {
        E.Rational(0x829A, 1, 250),          // 1/250 s
        E.Rational(0x829D, 28, 10),          // f/2.8
        E.Short(0x8827, 400),                // ISO 400
        E.Ascii(0x9003, "2026:10:11 05:51:25"),
        E.SRational(0x9204, -7, 10),         // -0.7 EV
        E.Rational(0x920A, 500, 10),         // 50 mm
        E.Long(0xA002, (uint)width), E.Long(0xA003, (uint)height),
        E.Ascii(0xA434, "FE 50mm F1.8"),
    };
}
