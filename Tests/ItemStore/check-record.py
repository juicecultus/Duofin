#!/usr/bin/env python3
"""Run record-merge regressions using production code and the checked-out SDK DTOs."""
from pathlib import Path
import argparse, shutil, subprocess, tempfile
p=argparse.ArgumentParser()
p.add_argument('--scratch',type=Path)
p.add_argument('--record',type=Path)
a=p.parse_args()
root=Path(__file__).resolve().parents[2]
sdk=root.parent/'SourcePackages/checkouts/jellyfin-sdk-swift'
with tempfile.TemporaryDirectory() as tmp:
    package=a.scratch or Path(tmp)
    package.mkdir(parents=True,exist_ok=True)
    models=package/'Models'; models.mkdir(exist_ok=True)
    for existing in models.glob('*.swift'): existing.chmod(0o644)
    for f in (sdk/'Sources/Entities').glob('*.swift'): shutil.copyfile(f,models/f.name)
    for name in ['Indirect.swift', 'StringCodingKey.swift']: shutil.copyfile(sdk/'Sources/Extensions'/name,models/name)
    sources=package/'Record'; sources.mkdir(exist_ok=True)
    for name in ['ItemRecord.swift','ItemPatch.swift','FieldRevisions.swift']:
        f=a.record if name=='ItemRecord.swift' and a.record else root/'Shared/Objects/ItemStore'/name
        shutil.copyfile(f,sources/name)
    shutil.copyfile(root/'Shared/Extensions/JSONSerialization.swift',sources/'JSONSerialization.swift')
    store=(root/'Shared/Objects/ItemStore/ItemStore.swift').read_text()
    start=store.index('    struct Update {'); end=start; depth=0
    for end in range(store.index('{',start),len(store)):
        if store[end]=='{': depth+=1
        if store[end]=='}': depth-=1
        if depth==0: break
    (sources/'Support.swift').write_text('enum ItemStore {\n'+store[start:end+1]+'\n}\nextension Collection { var isNotEmpty: Bool { !isEmpty } }\n')
    tests=package/'Tests';tests.mkdir(exist_ok=True)
    shutil.copyfile(root/'Tests/ItemStore/ItemRecordTests.swift',tests/'ItemRecordTests.swift')
    (package/'Package.swift').write_text('''// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "ItemStoreRegression", platforms: [.macOS(.v15)], targets: [
    .target(name: "JellyfinAPI", path: "Models"),
    .target(name: "Swiftfin", dependencies: ["JellyfinAPI"], path: "Record"),
    .testTarget(name: "ItemRecordTests", dependencies: ["Swiftfin", "JellyfinAPI"], path: "Tests")
])
''')
    subprocess.run(['xcrun','swift','test','--package-path',str(package),'--jobs','6'],check=True)
