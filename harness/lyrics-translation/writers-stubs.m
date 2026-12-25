// The translation harnesses compile AIServices.m but not the lyrics keeper or its writer store.
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsSources/LyricsWriters.h"

NSArray<NSString *> *SGLyricsWritersFor(NSString *trackID) { return nil; }
BOOL SGLyricsLookupSettled(NSString *trackID) { return YES; }
