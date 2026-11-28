# Feature 3 daily-driver verification

Use an unsigned Apple silicon debug build and a fresh app state or disposable macOS user. Start the [loopback HTTP/TLS fixture server](../../tools/serve-browser-fixtures.py) and run the shared Sight Xcode scheme's unit and UI tests. [Issue #28](https://github.com/Shreyasdbz/sight-browser/issues/28) tracks the interactive exit evidence.

| Surface | Automated check | Native exit check still required |
| --- | --- | --- |
| Profiles and private tabs | Distinct WebKit cookie stores, private teardown, separate workspace restore, private-mode accessibility label and relaunch. | Repeat across two named profiles with local storage and service workers. Switch with only the keyboard and VoiceOver. Confirm the Default profile can still restore an existing Feature 2 workspace. Named profile deletion and shared-profile windows are not implemented. |
| Camera and microphone | Permission input matches the selected, committed top-level origin; cross-origin and background contexts, deny, and selection changes do not grant. Revocation invalidates pending consent and preserves Back/Forward history. | Use a trusted fixture and physical camera/microphone. Exercise browser consent and macOS system denial independently, cross-origin iframe and background requests, navigation during consent, and Revoke Camera and Microphone Access. Confirm capture ends and a subsequent request prompts again. No remembered browser grant is written to disk. |
| Downloads | Authenticated loopback attachment, duplicate destination rejection, cancelled picker, write failure and private list teardown. | Use the actual destination sheet, cancel a slow transfer, test quarantine/metadata on the saved file and check that no file auto-opens. Transfers are session-only and cancel on profile switch. Private downloads explicitly saved to disk remain after private mode ends. |
| Local library and utilities | History and bookmark separation, regular-only persistence, private guards, removal, WebKit text search, and zoom/reset. | Check Find focus and next/previous matching, bookmark add/open/remove, history deletion, and menu and sheet accessibility. Zoom is per realized page, not a stored site setting. |

## Platform constraints

- The app-mediated media permission path covers camera and microphone. Public WKUIDelegate geolocation mediation is not available on the minimum SDK/OS; this feature does not promise location, website notifications, or a general browser permission API.
- Passkeys and platform credential integration are **not verified**. Do not infer availability from Safari or these unsigned tests; see the [platform feasibility gates](../research/platform.md#platform-feasibility-and-spike-gates).
- Unencrypted audio/video and device capture depend on the OS, WebKit, codecs and permissions. DRM playback, including FairPlay site compatibility, is **not verified**; there is no Widevine support claim or work-around.

In the exit report include the app SHA, OS build (minimum 15.4 and current supported system), hardware, actual fixture outcomes and any deviation. Separate interactive observation from CI results. Do not record site data or consent fixture secrets.
