#!/bin/bash
# builds lab copies of the sync modules from the worktree given as $1
set -e
W=${1:-/tmp/lab/wt-sync}; L=$(cd $(dirname $0); pwd); cd $L
skip="Analytics/ArchiveEditionRenderer.swift Analytics/YearInReviewService.swift Database/LibraryDatabase.swift Design/ArtworkPaletteExtractor.swift Models/KeyboardLayoutKeys.swift Models/Wave2PowerModels.swift Support/ExternalFFmpegBookmarkStore.swift Support/UserFacingErrorFormatter.swift"
ex=(); for s in $skip LinuxShim.swift; do ex+=(--exclude "/$s"); done
if command -v rsync >/dev/null; then rsync -rc "${ex[@]}" $W/Sources/SonoKeepCore/ Sources/SonoKeepCore/; else
 (cd $W/Sources/SonoKeepCore; find . -name '*.swift') | while read f; do f=${f#./}; case " $skip " in *" $f "*) continue;; esac; cmp -s $W/Sources/SonoKeepCore/$f Sources/SonoKeepCore/$f || cp $W/Sources/SonoKeepCore/$f Sources/SonoKeepCore/$f; done; fi
S=$W/Sources/SonoKeepSync; O=LabSrc/SonoKeepSync; I=LabSrc/SonoKeepIntegrations; T=LabTests
mkdir -p $O $I $T LabSrc/SonoKeepMetadata
put(){ cat > $1.new; cmp -s $1.new $1 && rm $1.new || mv $1.new $1; }
sed '/^\/\/ MARK: - Network.framework NWProtocolFramerImplementation/,$d;/^import Network/d' $S/SyncWireProtocol.swift | put $O/Wire.swift
{ echo 'import Foundation
import SonoKeepCore'; awk '/^\/\/ MARK: - Mac Server Handler Protocol/{p=1} p&&/^\/\/ MARK: -/&&!/Mac Server Handler Protocol/{exit} p' $S/SyncServiceEndpoints.swift; } | put $O/Handler.swift
{ echo 'import Foundation
import CryptoKit
import SonoKeepCore'; sed -n '5,/^\/\/ MARK: - Resumable/p' $S/SyncTransferTransport.swift | sed '$d'; } | put $O/Transfer.swift
{ echo 'import Foundation
public typealias OSStatus = Int32'; awk '/^public struct SyncPairingResult/{p=1} p{print} p&&/^}/{exit}' $S/SyncPairingManager.swift; awk '/^public enum SyncKeychainError|^public struct SyncPSKCredential|^public protocol SyncPSKStore|^public final class InMemorySyncPSKStore/{p=1} p{print} p&&/^}/{p=0}' $S/SyncTLSConfiguration.swift; } | put $O/Pair.swift
sed '/^#if os(macOS)/d;/^#endif/d;/^import Network/d;/^import Darwin/d' $W/Sources/SonoKeepIntegrations/Sync/MacCompanionSyncServer.swift | sed 's/Host.current().localizedName ?? "SonoKeep Mac"/"SonoKeep Mac"/;s/sysctlbyname(\("hw.model"\), nil/labsys(\1, nil/;s/sysctlbyname("hw.model", &buf/labsys("hw.model", \&buf/' | put $I/Server.swift
for t in SonoKeepIntegrationsTests/RandomPhoneSyncTests SonoKeepIntegrationsTests/PhonePushTests SonoKeepSyncTests/PhoneSyncRuleTests; do [ -f $W/Tests/$t.swift ] && put $T/$(basename $t).swift < $W/Tests/$t.swift; done; true
