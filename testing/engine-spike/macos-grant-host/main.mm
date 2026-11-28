// SPDX-License-Identifier: MPL-2.0
#import <Cocoa/Cocoa.h>
#include "include/cef_application_mac.h"
#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_request_context_capi.h"
#include <cstdio>

@interface GrantStudyApp : NSApplication<CefAppProtocol>
@property(nonatomic, assign, getter=isHandlingSendEvent) BOOL handlingSendEvent;
@end
@implementation GrantStudyApp
@synthesize handlingSendEvent = _handlingSendEvent;
- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent sendingEvent;
  [super sendEvent:event];
}
@end

static void setString(cef_string_t* out, NSString* value) {
  const char* utf8 = value.UTF8String;
  cef_string_utf8_to_utf16(utf8, strlen(utf8), out);
}

static bool openBrowser(cef_request_context_t* context, NSString* address) {
  cef_window_info_t window = {};
  window.size = sizeof(window);
  window.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  window.bounds.width = 920;
  window.bounds.height = 680;
  cef_browser_settings_t settings = {};
  settings.size = sizeof(settings);
  cef_string_t url = {};
  setString(&url, address);
  // CEF consumes the reference passed across the C API. Keep the caller’s reference.
  context->base.base.add_ref(&context->base.base);
  const bool queued = cef_browser_host_create_browser(&window, nullptr, &url, &settings, nullptr, context);
  cef_string_utf16_clear(&url);
  return queued;
}

// CEF retains these callbacks while the application is alive.
static cef_browser_process_handler_t processHandler;
static cef_app_t application;
static void staticLifetime(cef_base_ref_counted_t& base, size_t size) {
  base.size = size;
  base.add_ref = [](cef_base_ref_counted_t*) {};
  base.release = [](cef_base_ref_counted_t*) { return 0; };
  base.has_one_ref = [](cef_base_ref_counted_t*) { return 0; };
  base.has_at_least_one_ref = [](cef_base_ref_counted_t*) { return 1; };
}
static void openPrivate() {
  cef_request_context_settings_t memory = {};
  memory.size = sizeof(memory);
  auto* ephemeral = cef_request_context_create_context(&memory, nullptr);
  if (!ephemeral || !openBrowser(ephemeral, @"about:blank#sight-private")) abort();
  ephemeral->base.base.release(&ephemeral->base.base);
}
static void openContexts(cef_browser_process_handler_t*) {
  auto* regular = cef_request_context_get_global_context();
  if (!regular || !openBrowser(regular, @"about:blank#sight-regular")) abort();
  regular->base.base.release(&regular->base.base);
  openPrivate();
}

static void appendSwitch(cef_command_line_t* command, NSString* value) {
  cef_string_t name = {};
  setString(&name, value);
  command->append_switch(command, &name);
  cef_string_utf16_clear(&name);
}

int main(int argc, char** argv) { @autoreleasepool {
  [GrantStudyApp sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  auto env = NSProcessInfo.processInfo.environment;
  char canonical[PATH_MAX];
  if (!env[@"SIGHT_STUDY_ROOT"] || !realpath([env[@"SIGHT_STUDY_ROOT"] fileSystemRepresentation], canonical)) return 2;
  NSString* root = @(canonical);
  NSString* frameworks = NSBundle.mainBundle.privateFrameworksPath;
  const char* apiHash = cef_api_hash(CEF_API_VERSION, 0);
  if (!apiHash || strcmp(apiHash, CEF_API_HASH_PLATFORM) != 0) {
    fputs("CEF framework and SDK API hashes differ.\n", stderr);
    return 2;
  }
  cef_main_args_t args = {argc, argv};
  cef_settings_t settings = {};
  settings.size = sizeof(settings);
  setString(&settings.browser_subprocess_path, [frameworks stringByAppendingPathComponent:@"cefclient Helper.app/Contents/MacOS/cefclient Helper"]);
  setString(&settings.framework_dir_path, [frameworks stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"]);
  setString(&settings.root_cache_path, root);
  setString(&settings.cache_path, [root stringByAppendingPathComponent:@"Default"]);
  staticLifetime(processHandler.base, sizeof(processHandler));
  processHandler.on_context_initialized = openContexts;
  staticLifetime(application.base, sizeof(application));
  application.on_before_command_line_processing = [](cef_app_t*, const cef_string_t*, cef_command_line_t* command) {
    appendSwitch(command, @"use-mock-keychain");
    if (![NSProcessInfo.processInfo.environment[@"SIGHT_SYNTHETIC_POLICY_TEST"] isEqual:@"1"]) {
      appendSwitch(command, @"disable-extensions");
    }
  };
  application.get_browser_process_handler = [](cef_app_t*) { return &processHandler; };
  if (!cef_initialize(&args, &settings, &application, nullptr)) return 3;
  cef_string_utf16_clear(&settings.browser_subprocess_path);
  cef_string_utf16_clear(&settings.framework_dir_path);
  cef_string_utf16_clear(&settings.root_cache_path);
  cef_string_utf16_clear(&settings.cache_path);
  // The fixture driver closes the windows and signals quit on standard input.
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    char line[32];
    while (fgets(line, sizeof(line), stdin)) {
      if (strcmp(line, "new-private\n") == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ openPrivate(); });
      }
    }
    dispatch_async(dispatch_get_main_queue(), ^{ cef_quit_message_loop(); });
  });
  cef_run_message_loop();
  cef_shutdown();
  return 0;
} }
