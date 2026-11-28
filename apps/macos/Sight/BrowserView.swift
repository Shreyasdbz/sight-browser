// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import WebKit

/// Native browser chrome and a single AppKit mount point for the selected page.
struct BrowserView: View {
  @Bindable var browser: BrowserController
  @FocusState private var addressFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      tabStrip
      Divider()
      navigationBar
      if let warning = browser.sessionWarning {
        Text(warning).padding(6).accessibilityIdentifier("session-warning")
      }
      if let error = browser.status.error {
        Text(error).padding(6).accessibilityIdentifier("page-error")
      }
      Divider()
      if let page = browser.selectedPage {
        PageHost(page: page.webView)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          browser.ready ? "New Tab" : "Opening Sight", systemImage: "globe",
          description: Text(browser.ready ? "Enter an address or search to begin." : "")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onChange(of: browser.ready) {
      if browser.ready && browser.selectedPage == nil { addressFocused = true }
    }
    .onChange(of: browser.focusRequest) { addressFocused = true }
    .onChange(of: addressFocused) { browser.addressIsFocused = addressFocused }
  }

  private var tabStrip: some View {
    HStack(spacing: 6) {
      ScrollView(.horizontal) {
        HStack(spacing: 4) {
          ForEach(Array(browser.session.tabs.enumerated()), id: \.element.id) { index, tab in
            tabButton(tab, index: index)
          }
        }
      }
      .scrollIndicators(.hidden)
      control("New Tab", image: "plus", id: "new-tab", action: browser.openTab)
    }
    .padding(6)
    .disabled(!browser.ready)
  }

  private func tabButton(_ tab: BrowserTab, index: Int) -> some View {
    let title = tab.title.flatMap { $0.isEmpty ? nil : $0 } ?? tab.url?.host ?? "New Tab"
    let selected = browser.session.selectedID == tab.id
    return Button {
      browser.selectTab(tab.id)
      if browser.selectedPage != nil { addressFocused = false }
    } label: {
      Text(title).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 4)
        .background(
          selected ? Color.accentColor.opacity(0.22) : Color.clear, in: .rect(cornerRadius: 5))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityIdentifier("tab-\(index)")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu { Button("Close Tab") { browser.closeTab(tab.id) } }
  }

  private var navigationBar: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        control("Back", image: "chevron.left", id: "go-back", action: browser.goBack)
          .disabled(browser.selectedPage?.webView.canGoBack != true)
        control("Forward", image: "chevron.right", id: "go-forward", action: browser.goForward)
          .disabled(browser.selectedPage?.webView.canGoForward != true)
        if browser.status.isLoading {
          control("Stop Loading", image: "xmark", id: "stop-loading", action: browser.stop)
        } else {
          control("Reload", image: "arrow.clockwise", id: "reload", action: browser.reload)
        }
        TextField("Address or search", text: $browser.addressText)
          .focused($addressFocused)
          .accessibilityIdentifier("address")
          .disabled(!browser.ready)
          .onSubmit {
            if browser.submitAddress() {
              addressFocused = false
            }
          }
        control("Close Tab", image: "xmark.square", id: "close-tab", action: browser.closeSelected)
          .disabled(!browser.ready)
      }
      Text(browser.origin)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityLabel("Committed origin: \(browser.origin)")
        .accessibilityIdentifier("committed-origin")
    }
    .padding(6)
  }

  private func control(
    _ label: String, image: String, id: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) { Image(systemName: image) }
      .help(label)
      .accessibilityLabel(label)
      .accessibilityIdentifier(id)
  }
}

private struct PageHost: NSViewRepresentable {
  let page: WKWebView

  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ container: NSView, context: Context) {
    guard page.superview !== container else { return }
    for sibling in container.subviews { sibling.removeFromSuperview() }
    page.removeFromSuperview()
    page.frame = container.bounds
    page.autoresizingMask = [.width, .height]
    container.addSubview(page)
  }
}
