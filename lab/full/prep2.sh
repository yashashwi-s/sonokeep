#!/bin/bash
# after prep.sh: the whole transfer code, the real transcode cache, the phone's scheduler
set -e
W=$1; cd $(dirname $0); S=$W/Sources/SonoKeepSync; O=LabSrc/SonoKeepSync
put(){ cat > $1.new; cmp -s $1.new $1 && rm $1.new || mv $1.new $1; }
mkdir -p LabSrc/SonoKeep
{ echo 'import Foundation
import CryptoKit
import SonoKeepCore'; awk 'NR>=5 && /^\/\/ MARK: - Async\/Await Framed/{skip=1} /^\/\/ MARK: - Parallel Transport/{skip=0} /^\/\/ MARK: - QUIC Transport/{exit} NR>=5&&!skip' $S/SyncTransferTransport.swift | sed '/^import /d;s/.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey/.fileSizeKey/;s/vals?.volumeAvailableCapacityForImportantUsage/Int64?.none/;s/vals?.volumeAvailableCapacity/Int?.none/;s/, qos: .userInitiated, attributes: .concurrent//'; } | put $O/Transfer.swift
sed '/^#if os(macOS)/d;/^#endif/d' $W/Sources/SonoKeepIntegrations/Sync/MacSyncTranscodeCache.swift | put LabSrc/SonoKeepIntegrations/Cache.swift
sed 's/.volumeAvailableCapacityForImportantUsageKey,/.fileSizeKey/;/^ *.volumeAvailableCapacityKey$/d;s/values?.volumeAvailableCapacityForImportantUsage/Int64?.none/;s/values?.volumeAvailableCapacity/Int?.none/' $W/iOS/Sources/Sync/MobileSyncScheduler.swift | put LabSrc/SonoKeep/Scheduler.swift
[ -f $W/iOS/Tests/MobileSyncSpaceTests.swift ] && sed '/^import Network/d' $W/iOS/Tests/MobileSyncSpaceTests.swift | put LabTests/MobileSyncSpaceTests.swift
for t in RandomSongTransferTests; do put LabTests/$t.swift < $W/Tests/SonoKeepIntegrationsTests/$t.swift; done
python3 prep3.py $W
python3 - $W <<'P' | put LabTests/MobileSyncClientTests.swift
import sys,re
s=open(sys.argv[1]+'/iOS/Tests/MobileSyncClientTests.swift').read()
s=re.sub(r'    private var (\w+Dir: URL!)',r'    nonisolated(unsafe) private var \1',s)
i=s.index('func testWaveM5StudioProfileSync'); i=s.rindex('    }\n',0,i)+6
print(re.sub(r'^import Network\n','',s[:i],flags=re.M).replace('    private var ','    nonisolated(unsafe) private var ',0).replace('Dir: URL!','Dir: URL!')+'}')
P
