#!/bin/bash
# prepm.sh <ref> <dir>: Core plus the part of Metadata that needs no Apple decoder
set -e; K=$(cd "$(dirname "$0")" && pwd); R=$(git -C "$K" rev-parse --show-toplevel); W=${W:-/tmp/w}; bash $K/core.sh $1 $2; D=$W/$2; cp -r $K/shim $D/; rm -rf $D/shim/{ImageIO,AudioToolbox,Compression}
cat > $D/Package.swift <<'P'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SonoKeep", targets: [
 .systemLibrary(name: "SQLite3", path: "shim/SQLite3"),
 .target(name: "os", path: "shim/os"), .target(name: "Accelerate", path: "shim/Accelerate"),
 .target(name: "CoreGraphics", path: "shim/CoreGraphics"), .target(name: "CryptoKit", path: "shim/CryptoKit"),
 .target(name: "SonoKeepCore", dependencies: ["SQLite3","os","Accelerate","CoreGraphics"], swiftSettings: [.swiftLanguageMode(.v5)]),
 .target(name: "SonoKeepMetadata", dependencies: ["SonoKeepCore","CryptoKit","os"], swiftSettings: [.swiftLanguageMode(.v5)]),
 .testTarget(name: "SonoKeepMetadataTests", dependencies: ["SonoKeepMetadata"]),
])
P
rm -rf $D/Tests; mkdir -p $D/Tests/SonoKeepMetadataTests
git -C $R archive $1 Sources/SonoKeepMetadata Tests/SonoKeepMetadataTests/TestAudioFixtures.swift | tar -x -C $D
cd $D/Sources/SonoKeepMetadata; mkdir k; mv Formats/*.swift Media/{CueSheetEngine,LyricsManager,LRCBuilderEngine,TextEncodingDetector,LegacyTagText}.swift Importers/{MusicBeeImporter,PlaylistFileIO}.swift k/; find . -mindepth 1 -maxdepth 1 ! -name k -exec rm -rf {} +
sed 's/^public extension String/extension String/; /DispatchSerialQueue: /,/^}/d; /KeyboardLayoutKeys/,$d' $K/ZShim.swift | sed 's/public init(localized/init(localized/' > k/ZShim.swift
python3 -I - <<'P'
import re
p='k/BinaryUtils.swift';s=open(p).read()
s=re.sub(r'^import (ImageIO|CoreGraphics)\n','',s,flags=re.M)
s=re.sub(r'guard let src = CGImageSourceCreateWithData.*?return \(width, height, detectedMime\)','return (0, 0, detectedMime)',s,count=1,flags=re.S)
open(p,'w').write(s)
P
sed -i 's/^import Foundation$/import Foundation\nimport FoundationXML/' k/{MusicBeeImporter,PlaylistFileIO}.swift
git -C $R show $1:Sources/SonoKeepMetadata/Importers/ITunesLibraryImporter.swift | sed 's/^import Foundation$/import Foundation\nimport FoundationXML/' > k/ITunesLibraryImporter.swift
git -C $R show $1:Sources/SonoKeepMetadata/Workbench/FileOrganizer.swift > k/FileOrganizer.swift
python3 -I - <<'P'
import re
p='k/CueSheetEngine.swift';s=open(p).read()
a=s.index('    /// Splits a single-file album + CUE sheet');b=s.index('\n    }\n',a)+7
s=s[:a]+s[b:];open(p,'w').write(s)
P
cat >> k/ZShim.swift <<'S'
enum CFStringEncodings: UInt { case dosChineseTrad = 0x0423, dosKorean = 0x0422, GB_18030_2000 = 0x0632 }
func CFStringEncoding(_ r: UInt) -> UInt { r }
func CFStringConvertEncodingToNSStringEncoding(_ r: UInt) -> UInt { 0x80000000 | r }
S
git -C $R show $1:Sources/SonoKeepMetadata/Workbench/TagWorkbench.swift > k/TagWorkbench.swift
cp $K/ZDecoders.swift k/   # the sound decoders the tag code asks for lengths
sed -i '/^extension String { init(localized/d' k/ZShim.swift   # the one of the Core is public
for f in $(grep -l 'localized:' k/*.swift); do grep -q '^import SonoKeepCore' $f || sed -i '1i import SonoKeepCore' $f; done
T=$D/Tests/SonoKeepMetadataTests/TestAudioFixtures.swift
python3 -I - $T <<'P'
import re,sys
s=open(sys.argv[1]).read(); s=re.sub(r'^import (CoreGraphics|ImageIO|UniformTypeIdentifiers)\n','',s,flags=re.M)
a=s.index('    /// Generates a real valid image'); b=s.index('    static func uint16LE'); open(sys.argv[1],'w').write(s[:a]+s[b:])
P
