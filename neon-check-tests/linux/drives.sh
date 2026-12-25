#!/bin/bash
# drives.sh <git ref> <dir>: Core, tag code and copying to drives (PortableFolderSyncEngine). Conversion of songs and covers are left out.
set -e; K=$(cd "$(dirname "$0")" && pwd); R=$(git -C "$K" rev-parse --show-toplevel); W=${W:-/tmp/w}; bash "$K/tags.sh" "$1" "$2"; D=$W/$2
sed -i 's/ .testTarget(name: "SonoKeepMetadataTests", dependencies: \["SonoKeepMetadata"\])/ .target(name: "SonoKeepIntegrations", dependencies: ["SonoKeepMetadata"], swiftSettings: [.swiftLanguageMode(.v5)]),\n .testTarget(name: "SonoKeepIntegrationsTests", dependencies: ["SonoKeepIntegrations"], swiftSettings: [.swiftLanguageMode(.v5)])/' $D/Package.swift
rm -rf $D/Tests; mkdir -p $D/Tests/SonoKeepIntegrationsTests $D/Sources/SonoKeepIntegrations
git -C "$R" show "$1:Sources/SonoKeepIntegrations/Sync/PortableFolderSyncEngine.swift" > $D/Sources/SonoKeepIntegrations/Engine.swift
python3 -I - $D/Sources/SonoKeepIntegrations/Engine.swift <<'P'
import re,sys
s=open(sys.argv[1]).read()
s=re.sub(r'^import (AppKit|AudioToolbox|AVFoundation|ImageIO|SonoKeepAudio|UniformTypeIdentifiers)\n','',s,flags=re.M)
s=s.replace('#if os(macOS)\n','',1); i=s.rindex('#endif'); s=s[:i]+s[i+6:]
s=s.replace('import Darwin','import Glibc')
s=re.sub(r'(fm|FileManager\.default)\.replaceItemAt\(',r'\1.replaceForLinux(',s)   # Foundation's own fails on Linux
s=s.replace('try NSWorkspace.shared.unmountAndEjectDevice(at: url)','')
def body(name,new):
    global s
    a=s.index('func '+name); b=s.index('{\n',a)+2; e=s.index('\n    }\n',b); s=s[:b]+new+s[e:]
body('transcodeSandboxNative','        guard case .keepOriginal = rule else { throw CocoaError(.featureUnsupported) }\n        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)')
body('loadBaselineJPEGArtwork','        nil')
open(sys.argv[1],'w').write(s)
P
F=$(git -C "$R" grep -lE '(enum|struct|class|actor) CompanionFileCleaner' "$1" -- Sources | head -1); [ -n "$F" ] && git -C "$R" show "$1:${F#*:}" | sed "/^#if os(macOS)$/d; /^#endif$/d" > $D/Sources/SonoKeepIntegrations/CompanionFileCleaner.swift
python3 -I - $D/Sources/SonoKeepIntegrations/CompanionFileCleaner.swift <<'P'
import re,sys
s=open(sys.argv[1]).read(); i=s.find('func storesExtendedAttributes')
if i>0:
    a=s.index('{\n',i)+2; e=s.index('\n    }\n',i); s=s[:a]+'        return true\n'+s[e:]; open(sys.argv[1],'w').write(s)
P
cat > $D/Sources/SonoKeepIntegrations/ZReplace.swift <<'S'
import Foundation
extension FileManager {
    func replaceForLinux(_ old: URL, withItemAt new: URL) throws -> URL? {
        guard rename(new.path, old.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return old
    }
}
S
