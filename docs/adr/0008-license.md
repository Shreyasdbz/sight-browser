# 0008: License Sight under MPL-2.0

**Status:** Accepted.

**Decision:** Apply [Mozilla Public License 2.0](../../LICENSE) to Sight's first-party work unless explicitly stated otherwise. MPL's file-level copyleft keeps distributed changes to covered files available while allowing integration with independently licensed components. Use `SPDX-License-Identifier: MPL-2.0` in new first-party source files where the format permits it, and preserve existing license and attribution notices. Third-party dependencies, imported code and assets keep their own terms; review compatibility and record notices before inclusion.

**Alternatives and consequences:** MIT or Apache-2.0 are permissive but do not require sharing distributed modifications. GPL-style copyleft reaches a larger combined work, which can raise integration barriers. MPL-2.0 is a middle ground: when distributing executables, provide recipients with access to the corresponding MPL-covered source for that build and tell them how to obtain it. An optional hosted service is not subject to a separate network-use source trigger under MPL-2.0. See [Mozilla's MPL FAQ](https://www.mozilla.org/en-US/MPL/2.0/FAQ/).
