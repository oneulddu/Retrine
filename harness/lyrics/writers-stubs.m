// UI harnesses that link the real LyricsWriters.m have no Spotify metadata transport or AI service:
// a song's writers resolve only from SGLyricsNoteWriters (or nothing), which is all the view needs.
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsSources/LyricsWriters.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/SpotifyMetadata/SGSpotifyMetadata.h"

void SGSpotifyJSON(NSString *path, void (^done)(id json, NSInteger status)) {
    if (done) done(nil, 0);
}

SGLyricsQuery *SGLyricsQueryFor(NSString *trackID) { return nil; }

void SGLyricsAIIdentifySongwriters(NSString *trackID, NSString *title, NSString *artist, NSString *album,
                                   void (^done)(NSArray<NSString *> *writers, NSString *error)) {
    if (done) done(nil, nil);
}

BOOL SGLyricsLookupSettled(NSString *trackID) { return YES; }
BOOL SGLyricsAIWritersAllowed(void) { return YES; }
