using System.Globalization;
using System.IO;
using System.Windows.Data;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Wallfly.App.Controls;

/// <summary>
/// Loading attached images: read completely into memory (<see cref="BitmapCacheOption.OnLoad"/>), so the file is never
/// held open and "Remove image…" or deleting the meeting can delete it at once.
/// </summary>
public static class ImageFiles
{
    /// <summary>
    /// The decoded, frozen image; <paramref name="decodeHeight"/> decodes a thumbnail instead of the full size, and
    /// <paramref name="fitWithin"/> (pixels) decodes an image larger than that area down to it, keeping the aspect ratio
    /// (never larger than the file).
    /// </summary>
    /// <exception cref="IOException">The file is missing or unreadable.</exception>
    /// <exception cref="NotSupportedException">The file is not an image WPF can decode.</exception>
    public static BitmapSource Load(string path, int? decodeHeight = null, (double Width, double Height)? fitWithin = null)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var image = new BitmapImage();
        image.BeginInit();
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
        if (decodeHeight is int height) image.DecodePixelHeight = height;
        else if (fitWithin is { } area) FitDecode(image, stream, area);
        image.StreamSource = stream;
        image.EndInit();
        image.Freeze();
        return image;
    }

    /// <summary>Decodes at most <paramref name="area"/>: one side is set, the other follows from the aspect ratio; no upscaling.</summary>
    private static void FitDecode(BitmapImage image, FileStream stream, (double Width, double Height) area)
    {
        var frame = BitmapDecoder.Create(stream, BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0];
        var width = frame.PixelWidth;
        var height = frame.PixelHeight;
        stream.Position = 0;
        if (width <= 0 || height <= 0 || area.Width < 1 || area.Height < 1) return;
        if (width <= area.Width && height <= area.Height) return;
        if (area.Width / width <= area.Height / height) image.DecodePixelWidth = Math.Max(1, (int)area.Width);
        else image.DecodePixelHeight = Math.Max(1, (int)area.Height);
    }

    /// <summary>
    /// Like <see cref="Load"/>, but null instead of an exception (a missing or broken file shows an empty tile). Also a
    /// picture too big to decode (<see cref="OutOfMemoryException"/>) gives null.
    /// </summary>
    public static BitmapSource? TryLoad(string path, int? decodeHeight = null, (double Width, double Height)? fitWithin = null)
    {
        try { return Load(path, decodeHeight, fitWithin); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException
            or InvalidOperationException or FileFormatException or System.Runtime.InteropServices.COMException or OutOfMemoryException) { return null; }
    }
}

/// <summary>
/// File path → thumbnail for the image strip, decoded at <see cref="DecodeHeight"/> pixels (crisp up to 200 % display
/// scaling for a 64 px tile). Attachment files never change under their unique names, so decoded thumbnails are cached.
/// </summary>
public sealed class ThumbnailSource : IValueConverter
{
    private const int CacheLimit = 200;
    private static readonly Dictionary<string, ImageSource> Cache = new(StringComparer.OrdinalIgnoreCase);

    public int DecodeHeight { get; set; } = 128;

    public object? Convert(object? value, Type targetType, object? parameter, CultureInfo culture)
    {
        if (value is not string { Length: > 0 } path) return null;
        if (Cache.TryGetValue(path, out var cached)) return cached;
        if (ImageFiles.TryLoad(path, DecodeHeight) is not { } image) return null;
        if (Cache.Count >= CacheLimit) Cache.Clear();
        Cache[path] = image;
        return image;
    }

    public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => throw new NotSupportedException();
}
