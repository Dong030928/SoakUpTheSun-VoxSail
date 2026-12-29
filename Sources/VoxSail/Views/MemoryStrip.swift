import SailCore
import SwiftUI

struct MemoryStrip: View {
    @ObservedObject var nav: Navigator
    var compact = false
    private var choices: [RememberedPage] {
        nav.comparison.isEmpty ? nav.pages : nav.comparison
    }
    var body: some View {
        if let current = nav.page {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("回看 · #\(current.id)  " + current.app).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text("仅供对照").guideText(11.5)
                }
                if nav.comparison.count == 2 && !compact {
                    HStack(alignment: .top, spacing: 9) {
                        ForEach(nav.comparison) { page in
                            VStack {
                                picture(page)
                                Text("#\(page.id)  " + page.app).guideText(11.5)
                            }
                        }
                    }
                } else {
                    picture(current)
                    if choices.count > 1 {
                        HStack(spacing: 5) {
                            ForEach(choices) { page in
                                Button("#\(page.id)") { nav.showPage(page.id) }
                                    .buttonStyle(PressStyle(page.id == current.id ? .tinted : .quiet, compact: true))
                                    .disabled(nav.phase.active)
                                    .help("查看 " + page.app)
                            }
                        }.frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
    }
    @ViewBuilder func picture(_ page: RememberedPage) -> some View {
        if let data = page.thumbnail, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: compact ? 182 : 278)
                .clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityLabel("画面 \(page.id)")
        } else {
            Text(page.words.prefix(40).map(\.text).joined(separator: "  ")).guideText(12).lineLimit(5)
        }
    }
}
