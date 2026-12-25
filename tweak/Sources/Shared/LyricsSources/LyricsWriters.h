// The lyricists a song credits, as the lyrics view shows them at the end of the lines. The names
// come from Spotify's track credits first, then from the lyrics sheet itself, and only when neither
// names anyone from a configured AI service. Composers are never included. Main queue, except the
// pure parsers.
#import <Foundation/Foundation.h>

// Trimmed, unique names in their original order. Free text is split on the separators credits use
// ("/" "、" "," "，" ";" "；" and newlines); Exact only removes duplicates and empty names.
NSArray<NSString *> *SGLyricsWriterNames(id value);
NSArray<NSString *> *SGLyricsWriterNamesExact(id value);
// Apple Music's closing style: English uses comma-separated names ("A, B, C"); Chinese uses the
// enumeration comma ("A、B、C"). A single name is returned unchanged.
NSString *SGLyricsWritersJoined(NSArray<NSString *> *names, NSString *language);
// Lyricist metadata a lyrics service answered with: LRC's [lr:] and the opening credit rows of
// QRC, NetEase or any other sheet ("作词: …", "Lyrics by: …"). [au:] and "Written by: …" mix in
// the composer and are not read.
NSArray<NSString *> *SGLyricsWritersFromLRC(NSString *lrc);
NSArray<NSString *> *SGLyricsWritersFromLines(NSArray *lines);
// Spotify's track-credits-view reply. Only roles or artist subroles naming the lyricist count;
// the broad "Writers" group also holds composers, so it is filtered per artist by its subroles.
NSArray<NSString *> *SGLyricsWritersFromSpotifyCredits(id root);
// Normalized lyricist names from a provider metadata object: a non-empty plural list, then singular.
NSArray<NSString *> *SGLyricsWritersFromMetadata(id metadata);

// Main queue. The names resolved for a track, in the order they should be shown; nil until then.
NSArray<NSString *> *SGLyricsWritersFor(NSString *trackID);
// Main queue. A lyrics provider's lyricists. Spotify's own role-specific credits, when they exist,
// still replace these later; AI is never asked.
void SGLyricsNoteWriters(NSString *trackID, NSArray<NSString *> *names);
// Main queue. Asks Spotify's track credits once, then falls back to names noted from the lyrics
// sheet, then (only when an AI service is configured) asks AI for the lyricists. Idempotent per track.
void SGLyricsRequestWriters(NSString *trackID);
// Main queue. A lyrics lookup finished; lets a deferred AI fallback run only once the walk has settled.
void SGLyricsWritersLyricsSettled(NSString *trackID);
// Main queue. Imported lyrics changed: discard names learned from that sheet, not Spotify or AI.
void SGLyricsForgetLyricWriters(NSString *trackID);

// Main queue, object is the track ID, after the names shown for it changed.
extern NSNotificationName const SGLyricsWritersDidChangeNotification;
