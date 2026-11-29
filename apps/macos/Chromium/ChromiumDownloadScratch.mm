// SPDX-License-Identifier: MPL-2.0
#import "ChromiumDownloadScratch.h"
#import <dirent.h>
#import <fcntl.h>
#import <removefile.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

namespace {
constexpr int kOpenDirectory = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
constexpr char kDownloadParent[] = "org.sightbrowser.chromium-downloads";

bool ownerOnlyDirectory(int fd) {
  struct stat info;
  return fstat(fd, &info) == 0 && S_ISDIR(info.st_mode)
      && info.st_uid == getuid() && (info.st_mode & 0777) == 0700;
}

int lockDirectory(int fd, int flags) {
  int result;
  do { result = flock(fd, flags); } while (result == -1 && errno == EINTR);
  return result;
}

// The parent lock serializes mkdir/lease acquisition against every reaper. The
// child lock survives until clean shutdown, and the kernel releases it on crash.
bool reapDownloadDirectories(int parent) {
  int enumeration = openat(parent, ".", kOpenDirectory);
  if (enumeration == -1) return false;
  DIR *entries = fdopendir(enumeration);
  if (!entries) { close(enumeration); return false; }
  bool success = true;
  while (success) {
    errno = 0;
    dirent *entry = readdir(entries);
    if (!entry) { success = errno == 0; break; }
    NSString *name = [NSString stringWithUTF8String:entry->d_name];
    NSUUID *uuid = name ? [[NSUUID alloc] initWithUUIDString:name] : nil;
    if (![uuid.UUIDString isEqualToString:name]) continue;
    int child = openat(parent, entry->d_name, kOpenDirectory);
    if (child == -1) continue;
    if (ownerOnlyDirectory(child)) {
      if (lockDirectory(child, LOCK_EX | LOCK_NB) == 0) {
        // removefileat operates on symlinks themselves and stays on this volume.
        success = removefileat(parent, entry->d_name, nullptr, REMOVEFILE_RECURSIVE) == 0;
      } else if (errno != EWOULDBLOCK) {
        success = false;
      }
    }
    close(child);
  }
  closedir(entries);
  return success;
}
}

bool ChromiumDownloadScratch::prepare(NSString *temporaryDirectory) {
  if (parent_ != -1) return false;
  char canonical[PATH_MAX];
  if (!realpath(temporaryDirectory.fileSystemRepresentation, canonical)) return false;
  int temp = open(canonical, kOpenDirectory);
  if (temp == -1) return false;
  if (mkdirat(temp, kDownloadParent, 0700) == 0 || errno == EEXIST)
    parent_ = openat(temp, kDownloadParent, kOpenDirectory);
  close(temp);
  if (parent_ == -1) return false;

  NSString *name = NSUUID.UUID.UUIDString;
  const char *leaf = name.fileSystemRepresentation;
  bool locked = ownerOnlyDirectory(parent_) && lockDirectory(parent_, LOCK_EX) == 0;
  if (locked && reapDownloadDirectories(parent_) && mkdirat(parent_, leaf, 0700) == 0) {
    lease_ = openat(parent_, leaf, kOpenDirectory);
    if (lease_ != -1 && ownerOnlyDirectory(lease_) && lockDirectory(lease_, LOCK_EX | LOCK_NB) == 0) {
      NSString *base = [@(canonical) stringByAppendingPathComponent:@(kDownloadParent)];
      directory_ = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:name] isDirectory:YES];
    } else {
      if (lease_ != -1) close(lease_);
      lease_ = -1;
      unlinkat(parent_, leaf, AT_REMOVEDIR);
    }
  }
  if (locked) lockDirectory(parent_, LOCK_UN);
  if (directory_) return true;
  close(parent_);
  parent_ = -1;
  return false;
}

void ChromiumDownloadScratch::finish() {
  if (lease_ == -1) return;
  if (lockDirectory(parent_, LOCK_EX) == 0) {
    removefileat(parent_, directory_.lastPathComponent.fileSystemRepresentation, nullptr, REMOVEFILE_RECURSIVE);
    lockDirectory(parent_, LOCK_UN);
  }
  close(lease_);
  close(parent_);
  parent_ = lease_ = -1;
  directory_ = nil;
}
