"""Generate an isolated simulator harness; no actual camera upload or radio.
Cases: wine-empty, wine-result, wine-editor, wine-saved.
Synthetic initialization is appended only to the copied harness, never production.
"""
from pathlib import Path
import subprocess
import sys

source = Path(__file__).resolve().parents[1]
target = Path(sys.argv[1])
subprocess.run([sys.executable, str(source/'tools/prepare_detail_ui_test.py'), str(target)], check=True)
for file in [*target.glob('*.plist'), *target.glob('*.entitlements'), *(target/'Sources').rglob('*.swift'), target/'Vinlumis.xcodeproj/project.pbxproj']:
    text = file.read_text()
    file.write_text(text.replace('com.vinlumis.layouttest84', 'com.vinlumis.winelayout85'))
entry = target/'Sources/App/VinlumisApp.swift'
text = entry.read_text()
text = text.replace('name == "decant-running" || name.contains("remote-ended") ? [record] : []', 'name == "wine-saved" || name == "decant-running" || name.contains("remote-ended") ? [record] : []')
text = text.replace('if fixture.hasPrefix("settings") {', 'if fixture.hasPrefix("wine-") {\n                    WineLabelSection(model: model, client: hermes, layoutFixture: fixture)\n                } else if fixture.hasPrefix("settings") {')
entry.write_text(text)
view = target/'Sources/App/WineLabelRecognition.swift'
text = view.read_text()
text = text.replace('.onDisappear { cancelRecognition() }', '''.onDisappear { cancelRecognition() }
        .task {
            if ProcessInfo.processInfo.arguments.contains("--fixture=wine-editor"), let pending {
                openEditor(pending)
            }
        }''')
view.write_text(text)
with view.open('a') as file:
    file.write('''
// Test harness only; never compiled into the production target.
extension WineLabelSection {
    init(model: AppModel, client: HermesClient, layoutFixture: String) {
        self.model = model; self.client = client
        let wine = WineIdentity(producer: "示例酒庄", wineName: "黑皮诺", vintage: "2023", region: "勃艮第", country: "法国")
        let target = WineLabelDraft(wine: wine, context: context)
        if layoutFixture == "wine-result" || layoutFixture == "wine-editor" {
            _pending = State(initialValue: target)
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 240))
            let image = renderer.image { context in
                UIColor.secondarySystemBackground.setFill(); context.fill(CGRect(x: 0, y: 0, width: 180, height: 240))
                let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 19), .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
                ("示例酒标\\n\\n黑皮诺\\n2023" as NSString).draw(in: CGRect(x: 10, y: 40, width: 160, height: 180), withAttributes: attributes)
            }
            _labelImage = State(initialValue: image); _imageContext = State(initialValue: context)
        }
        if layoutFixture == "wine-editor" {
            _editTarget = State(initialValue: target); _editorWine = State(initialValue: wine)
        }
    }
}
''')
print(target)
