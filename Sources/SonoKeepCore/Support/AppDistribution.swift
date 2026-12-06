import Foundation

public enum AppDistribution {
    public static var isMacAppStore: Bool {
        #if MAC_APP_STORE
        return true
        #else
        return false
        #endif
    }
}
