import re,sys
W=sys.argv[1]; L='/tmp/lab/lab-full/LabSrc/'
rd=lambda p: open(W+'/'+p).read()
def put(p,s):
    try:
        if open(L+p).read()==s: return
    except OSError: pass
    open(L+p,'w').write(s)
s=rd('Sources/SonoKeepSync/SyncServiceEndpoints.swift')
mac=s[s.index('public struct SyncDiscoveredMac'):s.index('/// Discovers Mac SonoKeep sync servers')]
ses=s[s.index('public actor SyncClientSession {'):]
i=ses.index('        let handshake = SyncPairingManager.ClientHandshake('); j=ses.index('    /// Convenience pairing overload')
ses=ses[:i]+'''        let h = LabNet.shared.handler(resolvedEndpoint)
        try pskStore.savePSK(Data(repeating: 7, count: 32), forPeerID: h.serverPeerID)
        let r = SyncPairingResult(peerID: h.serverPeerID, displayName: h.serverDisplayName, deviceModel: h.serverDeviceModel, persistentPSK: Data(repeating: 7, count: 32))
        await h.didPairPeer(SyncPairingResult(peerID: clientPeerID, displayName: clientDisplayName, deviceModel: clientDeviceModel, persistentPSK: Data(repeating: 7, count: 32)))
        return r
    }

'''+ses[j:]
put('SonoKeepSync/Session.swift','import Foundation\nimport SonoKeepCore\n'+mac+ses)
m=rd('iOS/Sources/Sync/MobileSyncManager.swift')
m=re.sub(r'^import (Network|SwiftUI)\n','',m,flags=re.M)
i=m.index('    private func loadLocalStudioCustomisation()'); j=m.index('    private func buildUpdatedPlaylistSnapshot(')
m=m[:i]+'    private func loadLocalStudioCustomisation() -> SyncedStudioCustomisation? { nil }\n    private func applyIncomingStudioCustomisation(_ incoming: SyncedStudioCustomisation, peerID: String) async {}\n'+m[j:]
k=m.index('private struct MobileSyncManagerEnvironmentKey') if 'private struct MobileSyncManagerEnvironmentKey' in m else m.rindex('\n',0,m.index(': EnvironmentKey'))
m=m[:k]
b=rd('iOS/Sources/Sync/MobileSyncBackgroundTasks.swift')
b=re.sub(r'^ *.*localized(Additional)?Description = .*\n','',b,flags=re.M)
put('SonoKeep/BackgroundTasks.swift',b)
c=rd('iOS/Sources/Shared/MobileSharedContainer.swift')
def block(start):
    i=c.index(start); d=0
    for k in range(c.index('{',i),len(c)):
        d+= (c[k]=='{')-(c[k]=='}')
        if d==0: return c[i:k+1]+'\n'
g=block('public enum MobileAppGroup')
out='import Combine\nimport Foundation\nimport SonoKeepCore\nimport SonoKeepSync\n'+block('public enum MobileSyncPhase')+'@MainActor\n'+block('public protocol MobileSyncControlling')+'''@MainActor enum MobileAppContainer { static let shared = LabContainer() }
@MainActor final class LabContainer { var syncManager: MobileSyncManager { fatalError() } }
public enum MobileAppGroup {
    public static let identifier = "group.lab"
    public static let containerURL = FileManager.default.temporaryDirectory.appendingPathComponent("group")
    public static let musicDirectoryURL = containerURL.appendingPathComponent("Music")
    public static let artworkCacheDirectoryURL = containerURL.appendingPathComponent("Art")
}
extension Notification.Name { static let sonoKeepMobileSyncStateDidChange = Notification.Name("lab.sync"); static let sonoKeepMobileLibraryDidChange = Notification.Name("audio.sonokeep.mobile.libraryDidChange") }
'''
put('SonoKeep/Shared.swift',out)
m=m.replace('private var persistedState','var persistedState').replace('private struct Mobile','struct Mobile')
put('SonoKeep/Manager.swift',m)
