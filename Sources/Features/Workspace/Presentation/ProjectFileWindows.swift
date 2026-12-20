import SwiftUI

final class ProjectTransfer:ObservableObject {
    @Published var openedSecond = false
    @Published var split = false { didSet { if split { openedSecond = true } } }
    @Published var active = 0
    @Published var items:[ProjectEntry] = []
    @Published var move = false
    @Published var generation = 0
    @Published var working = false
    @Published var archiveJob:ArchiveWork?
}

struct ProjectFileWindows:View {
    let workspace:WorkspaceManager
    let preferences:EditorPreferences
    let vault:BiometricVaultService
    let timeline:FileTimelineAndArchiveService
    let ssh:SSHWorkspaceService
    let root:URL
    let epoch:UInt64
    let openEditor:()->Void
    let pickFolder:()->Void
    @StateObject private var transfer = ProjectTransfer()
    @Environment(\.dynamicTypeSize) var typeSize

    var body:some View {
        GeometryReader { geo in
            let compact = geo.size.width < 710 || typeSize.isAccessibilitySize
            VStack(spacing:0) {
                if transfer.split {
                    HStack {
                        if compact {
                            Picker("",selection:$transfer.active) {
                                Text("A").tag(0)
                                Text("B").tag(1)
                            }.pickerStyle(.segmented)
                        } else {
                            Text("A").frame(maxWidth:.infinity)
                            Image(systemName:"arrow.left.arrow.right")
                            Text("B").frame(maxWidth:.infinity)
                        }
                        Button { transfer.split = false } label: {
                            Image(systemName:"rectangle").frame(width:44,height:44)
                        }.accessibilityLabel(preferences.tr("Đóng","Close"))
                    }.padding(.horizontal).disabled(transfer.working)
                }
                HStack(spacing:0) {
                    pane(0,hide:(compact || !transfer.split) && transfer.active == 1,width:geo.size.width,compact:compact)
                    if transfer.openedSecond {
                        if !compact && transfer.split { Divider() }
                        pane(1,hide:(compact || !transfer.split) && transfer.active == 0,width:geo.size.width,compact:compact)
                    }
                }
            }
        }
        .overlay {
            if let job = transfer.archiveJob { ArchiveProgressPanel(job:job,preferences:preferences) }
        }
        .onDisappear { transfer.archiveJob?.cancel() }
    }

    func pane(_ index:Int,hide:Bool,width:CGFloat,compact:Bool) -> some View {
        ProjectFilesView(workspace:workspace,preferences:preferences,vault:vault,timeline:timeline,ssh:ssh,root:root,
                         epoch:epoch,openEditor:openEditor,pickFolder:pickFolder,transfer:transfer)
            .frame(width:compact || !transfer.split ? width : max(1,(width-1)/2))
            .frame(width:hide ? 0 : nil).clipped().opacity(hide ? 0 : 1)
            .accessibilityHidden(hide).allowsHitTesting(!hide)
    }
}
