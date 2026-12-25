#import "LyricsWriters.h"
#import "LyricsSources.h"
#import "Core/SGCore.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/SpotifyMetadata/SGSpotifyMetadata.h"

NSNotificationName const SGLyricsWritersDidChangeNotification = @"spotifyglass.lyrics.writersDidChange";

// The key is versioned with the role semantics: older caches could hold generic "Writers"
// (composers included), only the first recognized lyricist, or an AI guess from before Apple's
// lyrics TTML songwriters were read as the lyricist footer.
static NSString *const kSGWritersDefaultsKey = @"spotifyglass.lyrics.lyricists.v3";
static const NSUInteger kSGMaxSavedWriters = 512;
static const NSUInteger kSGMaxWriterAIRetries = 2;

#pragma mark - the resolved names

static NSInteger sgSourceRank(NSString *source) {
    if ([source isEqualToString:@"spotify"]) return 3;
    if ([source isEqualToString:@"lyrics"]) return 2;
    if ([source isEqualToString:@"ai"]) return 1;
    return 0;
}

@interface SGLyricsWriterEntry : NSObject
@property (nonatomic, copy) NSArray<NSString *> *names;
@property (nonatomic, copy) NSString *source;
@property (nonatomic) BOOL requested, spotifyDone, spotifyConfirmedEmpty, aiDone, aiDeferred;
@property (nonatomic) NSUInteger aiRetries;
@end

@implementation SGLyricsWriterEntry
@end

static NSMutableDictionary<NSString *, SGLyricsWriterEntry *> *sgWriterEntries;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *sgSavedWriters;
static BOOL sgSavedWritersLoaded;

static void sgLoadSavedWriters(void) {
    if (sgSavedWritersLoaded) return;
    sgSavedWritersLoaded = YES;
    sgSavedWriters = [NSMutableDictionary dictionary];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:@"spotifyglass.lyrics.writers"];
    [defaults removeObjectForKey:@"spotifyglass.lyrics.lyricists"];
    [defaults removeObjectForKey:@"spotifyglass.lyrics.lyricists.v2"];
    NSDictionary *saved = [defaults dictionaryForKey:kSGWritersDefaultsKey];
    if (![saved isKindOfClass:NSDictionary.class]) return;
    for (id track in saved) {
        if (sgSavedWriters.count >= kSGMaxSavedWriters) break;
        NSDictionary *item = [saved[track] isKindOfClass:NSDictionary.class] ? saved[track] : nil;
        if (![track isKindOfClass:NSString.class] || ![(NSString *)track length] || !item) continue;
        NSArray<NSString *> *names = SGLyricsWriterNamesExact(item[@"names"]);
        NSString *source = [item[@"source"] isKindOfClass:NSString.class] ? item[@"source"] : nil;
        if (!names.count || !sgSourceRank(source)) continue;
        sgSavedWriters[track] = @{@"names": names, @"source": source};
    }
}

static void sgSaveWriters(void) {
    [NSUserDefaults.standardUserDefaults setObject:[sgSavedWriters copy] forKey:kSGWritersDefaultsKey];
}

static SGLyricsWriterEntry *sgWriterEntry(NSString *track) {
    if (!sgWriterEntries) sgWriterEntries = [NSMutableDictionary dictionary];
    SGLyricsWriterEntry *entry = sgWriterEntries[track];
    if (entry) return entry;
    sgLoadSavedWriters();
    entry = [SGLyricsWriterEntry new];
    NSDictionary *saved = sgSavedWriters[track];
    entry.names = SGLyricsWriterNamesExact(saved[@"names"]);
    entry.source = saved[@"source"];
    sgWriterEntries[track] = entry;
    return entry;
}

static void sgPublishWriters(NSString *track, SGLyricsWriterEntry *entry) {
    if (!sgSavedWriters) sgLoadSavedWriters();
    if (entry.names.count && sgSourceRank(entry.source)) {
        while (sgSavedWriters.count >= kSGMaxSavedWriters && !sgSavedWriters[track]) {
            NSString *oldest = sgSavedWriters.allKeys.firstObject;
            if (!oldest) break;
            [sgSavedWriters removeObjectForKey:oldest];
        }
        sgSavedWriters[track] = @{@"names": entry.names, @"source": entry.source};
        sgSaveWriters();
    }
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsWritersDidChangeNotification object:track];
}

static BOOL sgApplyWriters(NSString *track, NSArray<NSString *> *names, NSString *source) {
    names = SGLyricsWriterNamesExact(names);
    if (!track.length || !names.count || !sgSourceRank(source)) return NO;
    SGLyricsWriterEntry *entry = sgWriterEntry(track);
    NSInteger oldRank = sgSourceRank(entry.source), newRank = sgSourceRank(source);
    if (oldRank > newRank) return NO;
    if (oldRank == newRank && (entry.names == names || [entry.names isEqual:names])) return NO;
    entry.names = names;
    entry.source = source;
    sgPublishWriters(track, entry);
    return YES;
}

NSArray<NSString *> *SGLyricsWritersFor(NSString *trackID) {
    if (!trackID.length) return nil;
    NSArray<NSString *> *names = sgWriterEntry(trackID).names;
    return names.count ? names : nil;
}

void SGLyricsNoteWriters(NSString *trackID, NSArray<NSString *> *names) {
    if (!trackID.length || !names.count) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGLyricsNoteWriters(trackID, names); });
        return;
    }
    sgApplyWriters(trackID, names, @"lyrics");
}

static void sgAfterSpotify(NSString *track) {
    SGLyricsWriterEntry *entry = sgWriterEntry(track);
    entry.spotifyDone = YES;
    if (entry.names.count || entry.aiDone) return;
    if (!SGLyricsAIAvailable().count || !SGLyricsAIWritersAllowed()) return;
    if (!SGLyricsLookupSettled(track)) {
        // A first sheet can be published while finer lyrics sources are still running. Do not
        // guess with AI before that walk has had its chance to name the lyricists. This asks the
        // walk itself, because the displayed sheet can stay provisional after a deferred answer.
        entry.aiDeferred = YES;
        return;
    }
    entry.aiDeferred = NO;
    SGLyricsQuery *query = SGLyricsQueryFor(track);
    NSString *title = query.title, *artist = query.artist, *album = query.album;
    if (!title.length || !artist.length) return;
    entry.aiDone = YES;
    SGLyricsAIIdentifySongwriters(track, title, artist, album, ^(NSArray<NSString *> *names, NSString *error) {
        if (names.count) {
            SGLyricsQuery *current = SGLyricsQueryFor(track);
            NSString *nowTitle = current.title ?: @"", *nowArtist = current.artist ?: @"", *nowAlbum = current.album ?: @"";
            BOOL same = [nowTitle isEqualToString:(title ?: @"")] &&
                [nowArtist isEqualToString:(artist ?: @"")] &&
                [nowAlbum isEqualToString:(album ?: @"")];
            if (!same) {
                // The track's names changed while AI was answering. Never attach the old song's
                // names to the new track; re-evaluate the current query instead.
                entry.aiDone = NO;
                if (current.title.length && current.artist.length) {
                    entry.aiDeferred = NO;
                    sgAfterSpotify(track);
                } else {
                    // Wait for the renamed walk's completion signal before asking the new song.
                    entry.aiDeferred = YES;
                }
                return;
            }
            sgApplyWriters(track, names, @"ai");
        } else if (entry.names.count) {
            return;
        } else if (!SGLyricsLookupSettled(track)) {
            // The transport guard refused the request because a newer lyrics lookup started.
            // That is not an AI failure: wait for that lookup again without spending the budget.
            entry.aiDone = NO;
            entry.aiDeferred = YES;
        } else {
            if (error.length) SGLog(@"lyrics writers: AI found none for %@", track);
            // A failed AI request may be retried when the track is visited again, but only a
            // bounded number of times in this session. Keep requested set so a revisit retries
            // only AI, without repeating the successful/empty Spotify lookup.
            if (entry.aiRetries < kSGMaxWriterAIRetries) {
                entry.aiRetries++;
                entry.aiDone = NO;
            }
        }
    });
}

static void sgFetchSpotifyWriters(NSString *track, NSUInteger attempt) {
    if (attempt > 1 || !SGLyricsIsSpotifyTrackID(track)) {
        sgAfterSpotify(track);
        return;
    }
    NSString *path = attempt == 0
        ? [NSString stringWithFormat:@"track-credits-view/v0/experimental/%@/credits", track]
        : [NSString stringWithFormat:@"track-credits-view/v0/track/%@/credits", track];
    SGSpotifyJSON(path, ^(id json, NSInteger status) {
        SGLyricsWriterEntry *entry = sgWriterEntry(track);
        if (!entry.requested) return;
        NSArray<NSString *> *names = status == 200 ? SGLyricsWritersFromSpotifyCredits(json) : @[];
        if (names.count) {
            entry.spotifyDone = YES;
            sgApplyWriters(track, names, @"spotify");
            SGLog(@"lyrics writers: Spotify credited %lu for %@", (unsigned long)names.count, track);
            return;
        }
        if (status == 200) entry.spotifyConfirmedEmpty = YES;
        if (attempt == 0) {
            sgFetchSpotifyWriters(track, 1);
            return;
        }
        SGLog(@"lyrics writers: Spotify had none for %@ (status %ld)", track, (long)status);
        if (entry.spotifyConfirmedEmpty) {
            sgAfterSpotify(track);
        } else {
            // No endpoint confirmed an empty credit list, so a transient failure must not become
            // permission to send the track details to AI. The next visit retries Spotify.
            entry.requested = NO;
            entry.spotifyDone = NO;
        }
    });
}

void SGLyricsWritersLyricsSettled(NSString *trackID) {
    if (!trackID.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGLyricsWritersLyricsSettled(trackID); });
        return;
    }
    SGLyricsWriterEntry *entry = sgWriterEntries[trackID];
    if (!entry || !entry.aiDeferred || entry.names.count) return;
    if (!entry.spotifyDone || !SGLyricsLookupSettled(trackID)) return;
    entry.aiDeferred = NO;
    sgAfterSpotify(trackID);
}

void SGLyricsForgetLyricWriters(NSString *trackID) {
    if (!trackID.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGLyricsForgetLyricWriters(trackID); });
        return;
    }
    SGLyricsWriterEntry *entry = sgWriterEntries[trackID];
    if (!sgSavedWriters) sgLoadSavedWriters();
    if (!entry) {
        NSDictionary *saved = sgSavedWriters[trackID];
        if ([saved[@"source"] isEqualToString:@"lyrics"]) {
            [sgSavedWriters removeObjectForKey:trackID];
            sgSaveWriters();
        }
        return;
    }
    if (![entry.source isEqualToString:@"lyrics"]) return;
    entry.names = nil;
    entry.source = nil;
    // Keep requested/spotifyDone: a Spotify request already in flight is not derived from the
    // imported sheet, and its answer must still be delivered instead of being discarded.
    entry.aiDone = NO;
    entry.aiDeferred = YES;
    entry.aiRetries = 0;
    [sgSavedWriters removeObjectForKey:trackID];
    sgSaveWriters();
    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsWritersDidChangeNotification object:trackID];
}

void SGLyricsRequestWriters(NSString *trackID) {
    if (!trackID.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGLyricsRequestWriters(trackID); });
        return;
    }
    SGLyricsWriterEntry *entry = sgWriterEntry(trackID);
    if (entry.requested) {
        if (SGLyricsAIAvailable().count && entry.spotifyDone && !entry.aiDone &&
            !entry.aiDeferred && !entry.names.count) sgAfterSpotify(trackID);
        return;
    }
    entry.requested = YES;
    if ([entry.source isEqualToString:@"spotify"]) return;
    if (SGLyricsIsSpotifyTrackID(trackID)) {
        entry.spotifyDone = NO;   // a new request must finish before resumed AI can use it
        entry.spotifyConfirmedEmpty = NO;
        sgFetchSpotifyWriters(trackID, 0);
    } else sgAfterSpotify(trackID);
}
