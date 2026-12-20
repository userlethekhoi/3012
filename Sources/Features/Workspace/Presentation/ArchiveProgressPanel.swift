import SwiftUI

struct ArchiveProgressPanel:View {
    let job:ArchiveWork
    let preferences:EditorPreferences

    var body:some View {
        ZStack {
            Color.black.opacity(0.24).ignoresSafeArea()
            TimelineView(.periodic(from:.now,by:0.2)) { _ in
                let state = job.snapshot
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Image(systemName:"doc.zipper").foregroundColor(.accentColor)
                        Text(title(state)).font(.headline)
                        Spacer(minLength:4)
                        Text("\(state.committing ? 100 : Int(state.fraction*100))%")
                            .font(.subheadline.monospacedDigit())
                    }
                    ProgressView(value:state.fraction)
                    if !state.name.isEmpty {
                        Text(state.name).font(.footnote).lineLimit(2).truncationMode(.middle)
                    }
                    Text(ByteCountFormatter.string(fromByteCount:state.bytes,countStyle:.file))
                        .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                    Button(role:.cancel) { job.cancel() } label: {
                        Text(preferences.tr("Hủy","Cancel")).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.bordered).disabled(state.cancelled || state.committing)
                }
                .padding(18).frame(maxWidth:380)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                .padding(14)
            }
        }
    }

    private func title(_ s:ArchiveWork.Snapshot) -> String {
        if s.cancelled { return preferences.tr("Đang hủy…","Cancelling…",zh:"正在取消…",ja:"キャンセル中…",ko:"취소 중…",ru:"Отмена…",es:"Cancelando…") }
        if s.committing { return preferences.tr("Đang hoàn tất…","Finishing…",zh:"正在完成…",ja:"完了処理中…",ko:"완료 중…",ru:"Завершение…",es:"Finalizando…") }
        if s.preparing { return preferences.tr("Đang chuẩn bị…","Preparing…",zh:"准备中…",ja:"準備中…",ko:"준비 중…",ru:"Подготовка…",es:"Preparando…") }
        return preferences.tr("Đang giải nén…","Extracting…",zh:"正在解压…",ja:"展開中…",ko:"압축 푸는 중…",ru:"Распаковка…",es:"Extrayendo…")
    }
}
