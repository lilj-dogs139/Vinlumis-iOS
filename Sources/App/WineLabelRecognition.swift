import SwiftUI
import PhotosUI
import UIKit

struct WineLabelSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var client: HermesClient
    @Environment(\.dismiss) private var dismiss
    @State private var cameraPresented = false
    @State private var albumPresented = false
    @State private var accountPresented = false
    @State private var photoPresented = false
    @State private var helpPresented = false
    @State private var photoItem: PhotosPickerItem?
    @State private var recognizing = false
    @State private var recognitionID: UUID?
    @State private var recognitionTask: Task<Void, Never>?
    @State private var pending: WineLabelDraft?
    @State private var editTarget: WineLabelDraft?
    @State private var editorWine = WineIdentity()
    @State private var editorPresented = false
    @State private var labelImage: UIImage?
    @State private var imageContext: WineLabelDraftContext?
    @State private var replacing = false
    @State private var message = ""
    @State private var photoRequest: PhotoRequest?

    private struct PhotoRequest {
        let id = UUID()
        let context: WineLabelDraftContext
        let segment: HermesSnapshot.Device.DecantCandidate?
    }

    private var context: WineLabelDraftContext {
        let record = model.currentWineRecord
        return .init(deviceID: model.id, hardwareID: model.cloudHardwareID, accountID: client.userID,
                     recordID: record?.recordID, revision: record?.revision, owner: record?.owner,
                     endedAt: record?.endedAt)
    }
    private var savedWine: WineIdentity? {
        guard let record = model.currentWineRecord, record.endedAt == nil, !record.wine.isEmpty else { return nil }
        return record.wine
    }
    private var recentWines: [WineIdentity] { WineLabelDraft.recent(model.visibleWineRecords.map(\.wine)) }
    private var currentSegment: HermesSnapshot.Device.DecantCandidate? {
        guard model.activity().isDecanting(at: Date()) else { return nil }
        return model.cloud?.decant
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Text("\(model.deviceName) · 本次记录").font(.caption).foregroundStyle(.secondary)
                if recognizing {
                    ProgressView("正在识别酒款").frame(maxWidth: .infinity, minHeight: 180)
                    Button("取消", role: .cancel, action: cancelRecognition).font(.subheadline)
                } else if let draft = pending {
                    wineSummary(draft.wine)
                    Button("确认使用") { save(draft) }
                        .buttonStyle(WinePrimaryButtonStyle()).accessibilityIdentifier("wine-confirm")
                    Button("修改信息") { openEditor(draft) }
                        .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("wine-edit")
                } else if let wine = savedWine, !replacing {
                    wineSummary(wine)
                    Label("已保存", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    Button("完成") { dismiss() }.buttonStyle(WinePrimaryButtonStyle())
                    HStack {
                        Button("更换酒款") { replacing = true; message = ""; labelImage = nil }
                        Spacer()
                        Button("修改信息") { openEditor(.init(wine: wine, context: context)) }
                            .foregroundStyle(.secondary).accessibilityIdentifier("wine-edit")
                    }.font(.subheadline)
                } else { entryActions }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("wine-message")
                }
            }.padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("本次酒款").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { helpPresented = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("酒款说明")
            }
        }
        .alert("酒款说明", isPresented: $helpPresented) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("识别后可直接确认使用。需要修改时点“修改信息”，酒标照片可点开放大。酒款归入本次记录，不改变醒酒计时。")
        }
        .sheet(isPresented: $cameraPresented) {
            if let request = photoRequest {
                CameraPicker { image in
                    cameraPresented = false
                    guard photoRequest?.id == request.id, request.context == context else { return }
                    recognize(image, request: request)
                } onCancel: { cameraPresented = false; photoRequest = nil }
                    .ignoresSafeArea()
            }
        }
        .photosPicker(isPresented: $albumPresented, selection: $photoItem, matching: .images)
        .sheet(isPresented: $accountPresented) { NavigationStack { HermesNativeSignInView(client: client) } }
        .sheet(isPresented: $photoPresented) {
            NavigationStack {
                if let labelImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: labelImage).resizable().scaledToFit().frame(width: max(labelImage.size.width, 320))
                    }.navigationTitle("酒标").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { photoPresented = false } } }
                }
            }
        }
        .sheet(isPresented: $editorPresented) { editor }
        .onChange(of: photoItem) { _, item in
            guard let item, let request = photoRequest, request.context == context else { return }
            let attempt = beginRecognition()
            recognitionTask = Task { @MainActor in
                defer { if recognitionID == attempt { photoItem = nil; recognizing = false } }
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    guard recognitionID == attempt else { return }
                    message = "无法读取照片，请重新选择。"; return
                }
                guard photoRequest?.id == request.id else { return }
                await recognizeImage(image, context: request.context, attempt: attempt, segment: request.segment)
            }
        }
        .onChange(of: context) { _, _ in invalidateDraft() }
        .onDisappear { cancelRecognition() }
    }

    private var entryActions: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Image(systemName: "wineglass").font(.largeTitle).foregroundStyle(.teal).padding(.bottom, 8)
                Text("这次喝哪款酒？").font(.title2.weight(.semibold))
                Text("拍下酒标，自动填写酒款").font(.subheadline).foregroundStyle(.secondary)
            }.padding(.vertical, 16)
            Button {
                openPhotoSource(camera: true)
            } label: { Label("拍酒标", systemImage: "camera") }
                .buttonStyle(WinePrimaryButtonStyle()).disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                .accessibilityIdentifier("wine-camera")
            HStack(spacing: 12) {
                Button { openPhotoSource(camera: false) } label: { Label("从相册选", systemImage: "photo") }
                    .accessibilityIdentifier("wine-album")
                Spacer()
                Button { openEditor(.init(wine: WineIdentity(), context: context)) } label: {
                    Label("手动填写", systemImage: "pencil")
                }.accessibilityIdentifier("wine-manual")
            }.font(.subheadline).padding(.vertical, 6)
            if !recentWines.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("最近用过").font(.subheadline.weight(.medium)).padding(.bottom, 8)
                    ForEach(Array(recentWines.enumerated()), id: \.offset) { _, wine in
                        Button {
                            pending = .init(wine: wine, context: context); labelImage = nil; message = ""
                        } label: {
                            HStack {
                                Image(systemName: "wineglass").foregroundStyle(.teal)
                                Text(wine.title).lineLimit(2).foregroundStyle(.primary)
                                Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.font(.subheadline).padding(.vertical, 14)
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }.padding(.top, 8)
            }
            Button("暂不填写") { dismiss() }.font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func wineSummary(_ wine: WineIdentity) -> some View {
        VStack(spacing: 12) {
            if let labelImage {
                Button { photoPresented = true } label: {
                    Image(uiImage: labelImage).resizable().scaledToFit().frame(height: 130)
                }.buttonStyle(.plain).accessibilityLabel("放大酒标照片")
            } else { Image(systemName: "wineglass").font(.largeTitle).foregroundStyle(.teal).padding(.vertical, 12) }
            Text(wine.producer.isEmpty ? wine.wineName : wine.producer).font(.title2.weight(.semibold))
            let name = [wine.producer.isEmpty ? "" : wine.wineName, wine.vintage].filter { !$0.isEmpty }.joined(separator: " · ")
            if !name.isEmpty { Text(name).font(.headline) }
            let origin = [wine.appellation, wine.region, wine.country].filter { !$0.isEmpty }.joined(separator: " · ")
            if !origin.isEmpty { Text(origin).font(.subheadline).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(24)
            .background(.background, in: RoundedRectangle(cornerRadius: 20)).accessibilityIdentifier("wine-summary")
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("酒庄／生产者") { TextField("酒庄名称", text: $editorWine.producer).multilineTextAlignment(.trailing) }
                    LabeledContent("酒名／地块") { TextField("酒名", text: $editorWine.wineName).multilineTextAlignment(.trailing) }
                    LabeledContent("年份") { TextField("可留空／NV", text: $editorWine.vintage).keyboardType(.asciiCapable).multilineTextAlignment(.trailing) }
                }
                DisclosureGroup("更多信息") {
                    TextField("法定产区", text: $editorWine.appellation)
                    TextField("地区", text: $editorWine.region)
                    TextField("国家", text: $editorWine.country)
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }.navigationTitle("修改信息").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editorPresented = false; message = "" } }
                    ToolbarItem(placement: .confirmationAction) { Button("完成", action: finishEditing).accessibilityIdentifier("wine-edit-done") }
                }
        }
    }

    private func openEditor(_ target: WineLabelDraft) {
        editTarget = target; editorWine = target.wine; message = ""; editorPresented = true
    }
    private func finishEditing() {
        guard var target = editTarget else { return }
        target.wine = editorWine.cleaned()
        guard target.context == context else { invalidateDraft(); return }
        guard !target.wine.producer.isEmpty || !target.wine.wineName.isEmpty else {
            message = "请填写酒庄或酒名。"; return
        }
        editorPresented = false; message = ""
        if pending != nil || savedWine == nil || replacing { pending = target }
        else { save(target) }
    }
    private func save(_ draft: WineLabelDraft) {
        guard draft.canSave(in: context) else { invalidateDraft(); return }
        pending = nil; replacing = false; message = ""
        model.setWine(draft.wine); imageContext = context
    }
    private func beginRecognition() -> UUID {
        cancelRecognition(); let id = UUID(); recognitionID = id; recognizing = true; message = ""; return id
    }
    private func cancelRecognition() {
        recognitionTask?.cancel(); recognitionTask = nil; recognitionID = nil; recognizing = false; photoItem = nil
    }
    private func invalidateDraft() {
        let hadDraft = pending != nil || recognizing || editorPresented
        cancelRecognition(); pending = nil; editTarget = nil; editorPresented = false
        photoPresented = false; cameraPresented = false; albumPresented = false; photoRequest = nil
        if imageContext != context { labelImage = nil; imageContext = nil }
        if hadDraft { message = "本次记录已切换，请重新选择酒款。" }
    }
    private func openPhotoSource(camera: Bool) {
        guard client.authenticated else { accountPresented = true; return }
        photoRequest = PhotoRequest(context: context, segment: currentSegment)
        if camera { cameraPresented = true } else { albumPresented = true }
    }
    private func recognize(_ image: UIImage, request: PhotoRequest) {
        guard photoRequest?.id == request.id, request.context == context else { return }
        let attempt = beginRecognition()
        recognitionTask = Task { @MainActor in
            defer { if recognitionID == attempt { recognizing = false } }
            await recognizeImage(image, context: request.context, attempt: attempt, segment: request.segment)
        }
    }
    @MainActor private func recognizeImage(_ image: UIImage, context photographedContext: WineLabelDraftContext,
                                         attempt: UUID, segment: HermesSnapshot.Device.DecantCandidate?) async {
        guard client.authenticated, photographedContext == context, recognitionID == attempt, !Task.isCancelled else { return }
        guard let jpeg = image.vinlumisJPEG() else { message = "照片处理失败，请重新拍摄。"; return }
        do {
            let result = try await client.recognizeWineLabel(jpeg: jpeg)
            guard !Task.isCancelled, recognitionID == attempt, photographedContext == context else { return }
            let wine = result.editable(observedStart: Date(), detectorSegmentID: segment?.segmentID).cleaned()
            guard result.labelVisible, !wine.producer.isEmpty || !wine.wineName.isEmpty else {
                message = "没有读到酒款，请重拍或手动填写。"; return
            }
            pending = .init(wine: wine, context: photographedContext)
            labelImage = image; imageContext = photographedContext; message = ""
        } catch {
            guard !Task.isCancelled, recognitionID == attempt, photographedContext == context else { return }
            message = error.localizedDescription
        }
    }
}

private struct WinePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(.white).background(Color.teal.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    var onCancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera; controller.cameraCaptureMode = .photo; controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPicker
        init(parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage else { parent.onCancel(); return }
            parent.onImage(image)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onCancel() }
    }
}

private extension UIImage {
    func vinlumisJPEG() -> Data? {
        let longest = max(size.width, size.height), scale = min(1, 1600 / longest)
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: target)); draw(in: CGRect(origin: .zero, size: target))
        }
        for quality in [0.82, 0.68, 0.52] {
            if let data = normalized.jpegData(compressionQuality: quality), data.count <= 4 * 1024 * 1024 { return data }
        }
        return nil
    }
}
