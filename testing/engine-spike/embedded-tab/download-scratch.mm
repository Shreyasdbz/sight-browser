// SPDX-License-Identifier: MPL-2.0
#import "ChromiumDownloadScratch.h"
#include <cstdio>

// A separate process owns each lease. The parent coordinates shutdown or SIGKILL via stdin.
int main(int argc, char **argv) {
  @autoreleasepool {
    ChromiumDownloadScratch scratch;
    if (argc != 2 || !scratch.prepare(@(argv[1]))) return 1;
    puts(scratch.directory().fileSystemRepresentation);
    fflush(stdout);
    if (getchar() == 'q') scratch.finish();
  }
  return 0;
}
