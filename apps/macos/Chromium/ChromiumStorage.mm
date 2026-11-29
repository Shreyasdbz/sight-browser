// SPDX-License-Identifier: MPL-2.0
#import "ChromiumStorage.h"
#import <sys/stat.h>
#import <unistd.h>

#if SIGHT_CEF_STORAGE_QUALIFICATION
#import <Security/Security.h>
static constexpr char kService[] = "Sight Safe Storage";
static constexpr char kAccount[] = "Sight";
static constexpr char kProvider[] = "system/" SIGHT_CEF_TEAM_ID;

// Check the actual running executable before CEF can initialize OSCrypt.
static bool signedForQualification() {
  NSString *policy = @"anchor apple generic and identifier \"com.sightbrowser.Sight\" and "
                       "certificate leaf[field.1.2.840.113635.100.6.1.13] exists and "
                       "certificate leaf[subject.OU] = \"" SIGHT_CEF_TEAM_ID "\"";
  SecRequirementRef requirement = nullptr;
  SecCodeRef executable = nullptr;
  bool valid = SecRequirementCreateWithString((__bridge CFStringRef)policy, kSecCSDefaultFlags, &requirement) == errSecSuccess
      && SecCodeCopySelf(kSecCSDefaultFlags, &executable) == errSecSuccess
      && SecCodeCheckValidity(executable, kSecCSDefaultFlags, requirement) == errSecSuccess;
  if (executable) CFRelease(executable);
  if (requirement) CFRelease(requirement);
  return valid;
}
#else
static constexpr char kService[] = "Sight Development Safe Storage";
static constexpr char kAccount[] = "Sight Development";
static constexpr char kProvider[] = "mock";
#endif

// Opening a Chromium cookie DB with a different key can delete rows as it reads them.
// Claim an empty run once. Preserve unknown and mismatched profiles for recovery.
static bool claimStorage(NSString *directory) {
  // Layout 1 put regular browsing data in CEF's parent for private sessions.
  // Refuse those study profiles before CEF can load them with the new layout.
  NSString *identity = [NSString stringWithFormat:@"2\n%s\n%s\n%s\n", kProvider, kService, kAccount];
  NSData *expected = [identity dataUsingEncoding:NSUTF8StringEncoding];
  NSString *binding = [directory stringByAppendingPathComponent:@"SightStorageIdentity"];
  NSArray *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil];
  if (!entries) return false;
  if (entries.count == 0) {
    return [expected writeToFile:binding options:NSDataWritingWithoutOverwriting error:nil];
  }
  struct stat info;
  if (lstat(binding.fileSystemRepresentation, &info) || !S_ISREG(info.st_mode)
      || info.st_size != static_cast<off_t>(expected.length)) return false;
  return [[NSData dataWithContentsOfFile:binding] isEqualToData:expected];
}

bool ChromiumStorage::prepare() {
  const char *run = getenv("SIGHT_CHROMIUM_STORAGE_RUN");
  const char *real = getenv("SIGHT_CHROMIUM_QUALIFY_KEYCHAIN");
#if SIGHT_CEF_STORAGE_QUALIFICATION
  if (!run || !real || strcmp(real, "1") || !signedForQualification()) return false;
#else
  if (real || ![NSBundle.mainBundle.bundleIdentifier isEqual:@"org.sightbrowser.ChromiumStudy"]) return false;
#endif
  NSString *workspace;
  if (run) {
    NSString *token = [NSString stringWithUTF8String:run];
    NSUUID *uuid = token ? [[NSUUID alloc] initWithUUIDString:token] : nil;
    if (!uuid || ![uuid.UUIDString isEqualToString:token]) return false;
    // Only a caller-created, owner-only directory directly inside the user temp directory.
    // Resolve the system temp path once; refuse symlinks for the run directory itself.
    char temporary[PATH_MAX];
    if (!realpath(NSTemporaryDirectory().fileSystemRepresentation, temporary)) return false;
    NSString *name = [@"sight-storage-" stringByAppendingString:token];
    NSString *candidate = [@(temporary) stringByAppendingPathComponent:name];
    struct stat info;
    if (lstat(candidate.fileSystemRepresentation, &info) || !S_ISDIR(info.st_mode)
        || info.st_uid != getuid() || (info.st_mode & 0777) != 0700) return false;
    if (!claimStorage(candidate)) return false;
    root_ = candidate;
    workspace = [candidate stringByAppendingPathComponent:[@"Workspace-" stringByAppendingString:token]];
  } else {
    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"sight-chromium.XXXXXX"];
    std::string path(pattern.fileSystemRepresentation);
    if (!mkdtemp(path.data())) return false;
    char canonical[PATH_MAX];
    if (!realpath(path.c_str(), canonical)) {
      rmdir(path.c_str());
      return false;
    }
    disposable_ = true;
    root_ = @(canonical);
    workspace = [root_ stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  }
  char darwinTemp[PATH_MAX];
  size_t size = confstr(_CS_DARWIN_USER_TEMP_DIR, darwinTemp, sizeof(darwinTemp));
  if (size && size <= sizeof(darwinTemp) && downloads_.prepare(@(darwinTemp))
      && setenv("SIGHT_TEST_SESSION_PATH", workspace.fileSystemRepresentation, 1) == 0) return true;
  finish();
  return false;
}

void ChromiumStorage::configure(CefSettings& settings) const {
  CefString(&settings.root_cache_path) = root_.UTF8String;
  CefString(&settings.cache_path) = std::string(root_.UTF8String) + "/Default";
  CefString(&settings.keychain_service_name) = kService;
  CefString(&settings.keychain_account_name) = kAccount;
}

void ChromiumStorage::configureCommandLine(CefCommandLine& command) const {
#if !SIGHT_CEF_STORAGE_QUALIFICATION
  command.AppendSwitch("use-mock-keychain");
#endif
}

void ChromiumStorage::finish() {
  downloads_.finish();
  if (disposable_ && root_) [NSFileManager.defaultManager removeItemAtPath:root_ error:nil];
  disposable_ = false;
  root_ = nil;
}
