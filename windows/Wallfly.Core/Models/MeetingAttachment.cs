using System.Text.Json;
using System.Text.Json.Serialization;

namespace Wallfly.Core;

/// <summary>
/// Windows addition (<see cref="Meeting.Attachments"/>): one image pasted into "My notes" with Ctrl+V. Only the metadata
/// lives in the meeting file; the image is <c>Attachments\&lt;MeetingID&gt;\&lt;FileName&gt;</c> in the library. Attachments
/// are only attached: they never reach the notes enhancement or the meeting chat.
/// </summary>
public sealed class MeetingAttachment
{
    public Guid Id { get; set; } = Guid.NewGuid();
    /// <summary>A bare file name inside the meeting's attachment folder (never a path).</summary>
    public string FileName { get; set; } = "";
    public DateTimeOffset AddedAt { get; set; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
}
