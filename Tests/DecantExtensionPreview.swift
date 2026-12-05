// Synthetic layout evidence using the production extension controls.
import SwiftUI
import AppKit

@main struct DecantExtensionPreview {
    @MainActor static func main() throws {
        let content = VStack(alignment: .leading, spacing: 20) {
            Text("醒酒延时").font(.title2.bold())
            ForEach([false, true], id: \.self) { expired in
                VStack(alignment: .leading, spacing: 12) {
                    Text("试饮提醒").font(.subheadline.weight(.medium))
                    Text(expired ? "试饮提醒已到点" : "1:18:41").monospacedDigit()
                    DecantExtensionButtons(expired: expired) { _ in }
                    Button("取消试饮提醒") {}
                }.padding(16).background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 14))
            }
        }.padding(20).frame(width: 360).background(Color.white).foregroundStyle(.black)
            .tint(.blue).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content); renderer.scale = 2
        guard let image = renderer.cgImage else { fatalError("No preview image") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
