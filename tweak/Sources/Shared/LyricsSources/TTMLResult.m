#import "LyricsSources.h"

// Keep the provider adapter separate from the standalone TTML parser.
SGLyricsResult *SGTTMLResult(NSString *xml, BOOL wordTimed) {
    NSArray<NSString *> *lyricists = nil;
    NSArray<SGKaraokeLine *> *lines = SGTTMLRead(xml, &lyricists);
    if (!lines) return nil;
    SGLyricsResult *result = [SGLyricsResult new];
    result.synced = SGKaraokeLinesTiming(lines) != SGKaraokeTimingNone;
    result.wordTimed = result.synced && wordTimed;
    result.karaokeLines = lines;
    NSArray<NSNumber *> *starts;
    NSArray<NSString *> *texts;
    SGLyricsPageLines(lines, &starts, &texts);
    result.starts = starts;
    result.texts = texts;
    result.lyricists = lyricists;
    return result;
}
