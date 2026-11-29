// SPDX-License-Identifier: MPL-2.0
import Foundation
import PDFKit

func require(_ condition: Bool, _ message: String) {
  if !condition {
    print(message)
    exit(1)
  }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
var fragmented = false
for page in ["short", "long", "paper", "break"] {
  for mode in ["default", "sized", "screen"] {
    let name = "\(page)-\(mode).pdf"
    guard let pdf = PDFDocument(url: directory.appendingPathComponent(name)),
          let first = pdf.page(at: 0), let text = pdf.string else {
      print("Unreadable PDF: \(name)")
      exit(1)
    }
    let bounds = first.bounds(for: .mediaBox)
    let screen = text.contains("Screen layout specimen.")
    let wide = text.contains("Wide column")
    print("\(name)   \(pdf.pageCount) sheets   \(bounds.size) pt   screen=\(screen) wide=\(wide)")
    require(text.contains("First page specimen.") && text.contains("Last page specimen."), "Missing page content")
    require(screen == (mode == "screen"), "Unexpected media selection")
    require(wide == (mode != "default") && text.contains("Narrow column") != wide, "Unexpected responsive width")
    if mode == "screen" {
      require(abs(bounds.width - 960) < 1, "Unexpected screen width")
      require(bounds.height > (page == "long" ? 13000 : 1700), "Unexpected screen height")
      if page == "paper" || page == "break" {
        if pdf.pageCount > 1 { fragmented = true }
      } else {
        require(pdf.pageCount == 1, "Ordinary screen export fragmented")
      }
    }
  }
}
if fragmented {
  print("Screen-layout gate open: author paper rules fragmented a continuous screen page.")
  exit(2)
}
print("All fixtures preserved a single screen page. Qualify the Sight integration next.")
