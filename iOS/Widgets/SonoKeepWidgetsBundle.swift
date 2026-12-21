import SwiftUI
import WidgetKit

@main
struct SonoKeepWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SonoKeepNowPlayingWidget()
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            SonoKeepPlaybackLiveActivity()
        }
        #endif
        if #available(iOS 18.0, *) {
            SonoKeepPlaybackControlWidget()
            SonoKeepOpenControlWidget()
            SonoKeepNextTrackControlWidget()
            SonoKeepPreviousTrackControlWidget()
            SonoKeepResumeQueueControlWidget()
            SonoKeepLoveTrackControlWidget()
            SonoKeepConfiguredTargetControlWidget()
            SonoKeepBookmarkControlWidget()
            SonoKeepEQBypassControlWidget()
        }
    }
}
