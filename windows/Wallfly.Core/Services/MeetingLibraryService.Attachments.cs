using Wallfly.Core.Persistence;
using Wallfly.Core.Text;

namespace Wallfly.Core.Services;

/// <summary>
/// Windows addition: images pasted into "My notes" (Ctrl+V). The image files live in <c>Attachments\&lt;MeetingID&gt;\</c>,
/// the meeting keeps only their metadata (<see cref="Meeting.Attachments"/>). They are only attached: the enhancement and
/// the meeting chat never read them.
/// </summary>
public sealed partial class MeetingLibraryService
{
    /// <summary>
    /// Saves <paramref name="content"/> (PNG for a pasted bitmap, a pasted image file unchanged) as a new image of the
    /// meeting and marks the meeting for saving. Allowed during a recording; refused while the library moves (the file would
    /// stay behind) or the app quits. Null when nothing was attached; a failure is shown in the banner.
    /// </summary>
    public MeetingAttachment? AddAttachment(Guid meetingID, byte[] content, string extension)
    {
        ArgumentNullException.ThrowIfNull(content);
        if (closing) return null;
        if (IsMovingLibrary) { Error = CoreMessages.WaitForLibraryMove; return null; }
        if (Find(meetingID) is not { } meeting) return null;
        if (content.Length > MeetingLibrary.MaxAttachmentBytes) { Error = CoreMessages.AttachmentTooLarge; return null; }
        MeetingAttachment attachment;
        try { attachment = Library.AddAttachment(meetingID, content, extension, time.GetUtcNow()); }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            Error = CoreMessages.AttachmentNotSaved(failure.Message);
            return null;
        }
        (meeting.Attachments ??= []).Add(attachment);
        MarkDirty(meeting);
        Updated?.Invoke();
        return attachment;
    }

    /// <summary>
    /// Deletes one image of the meeting (file first, then the entry); the key disappears again with the last image. False
    /// when nothing was removed; a failure is shown in the banner and keeps the image.
    /// </summary>
    public bool RemoveAttachment(Guid meetingID, Guid attachmentID)
    {
        if (closing) return false;
        if (IsMovingLibrary) { Error = CoreMessages.WaitForLibraryMove; return false; }
        if (Find(meetingID) is not { Attachments: { } attachments } meeting
            || attachments.FirstOrDefault(item => item.Id == attachmentID) is not { } attachment) return false;
        try { Library.RemoveAttachment(meetingID, attachment.FileName); }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            Error = CoreMessages.AttachmentNotRemoved(failure.Message);
            return false;
        }
        attachments.Remove(attachment);
        if (attachments.Count == 0) meeting.Attachments = null;
        MarkDirty(meeting);
        Updated?.Invoke();
        return true;
    }

    /// <summary>The absolute path of an image of the meeting; null for a stored name that is not a plain image file name.</summary>
    public string? AttachmentPath(Guid meetingID, MeetingAttachment attachment) => Library.AttachmentPath(meetingID, attachment.FileName);
}
