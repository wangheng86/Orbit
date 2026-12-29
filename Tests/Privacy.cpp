// Tests the policy in memory without opening any protected path.
#include "../Sources/Bulk.cpp"
#include <cassert>
int main() {
    using enum Area;
    assert(initialArea(nullptr)==other);
    assert(initialArea("/System/Volumes/Data")==root);
    assert(initialArea("/Users/demo")==home);
    assert(initialArea("/System/Volumes/Data/Users/demo/Library")==library);
    assert(initialArea("/Users/demo/Library/Application Support")==support);
    for(auto path:{"/Users/demo/Downloads", "/Users/demo/Documents", "/Users/demo/Desktop",
                  "/Users/demo/Library/Containers", "/Users/demo/Library/Group Containers",
                  "/System/Volumes/Data/Users/demo/Library/Mail", "/private/var/folders",
                  "/Library/Application Support/com.apple.TCC"})
        assert(initialArea(path)==exclude);
    assert(initialArea("/Users/demo/project/Downloads")==other);
    assert(initialArea("/Users/demo/Documents/Project")==other);
    assert(initialArea("/Volumes/External/Library")==other);
    // A skipped entry must not make a folder look more recently edited.
    OrbitEntry files[3]{};
    files[0].modified = 120;
    files[1].modified = 150;
    files[1].note = 4;
    files[2].modified = 900;
    files[2].note = 6;
    files[0].size = 123;
    OrbitDirectory dir{files,3,0,0,0};
    OrbitEntry folder{};
    folder.directory = &dir;
    folder.folder = 1;
    folder.modified = 1000;
    Engine engine;
    engine.cutoff = 140;
    OrbitEntry items[3]{folder,{},{}};
    items[1].modified = 140; // At the cutoff is not older than a year.
    items[1].size = 67;
    items[2].size = 40;
    // Use one postorder traversal, like the production path.
    OrbitDirectory top{items,3,0,0,0};
    OrbitEntry tree{};
    tree.directory = &top;
    assert(engine.sum(tree)==150 && tree.incomplete);
    assert(dir.latestFile==150 && dir.oldBytes==123);
    assert(tree.size==230 && top.oldBytes==123 && top.undatedBytes==40);

    // File counts are independent of parent timestamps and operation counts.
    OrbitEntry sample[9]{};
    for (auto &e:sample) e.size = 1'000'000;
    sample[0].created = 90; sample[0].modified = 100; // both dates, once
    sample[1].created = 85;
    sample[2].modified = 65;
    sample[3].modified = 101; // after this scan
    sample[4].created = 95; sample[4].note = 4; // duplicate link
    sample[5].modified = 99; sample[5].dataless = 1;
    sample[6].modified = 99; sample[6].note = 6;
    sample[7].created = 99; sample[7].size = 999'999;
    sample[8].modified = 91; sample[8].size = 0;
    OrbitDirectory samples{sample,9,0,0,0};
    OrbitEntry scope{};
    scope.directory = &samples;
    scope.folder = 1;
    scope.modified = 99;
    OrbitWindowBounds bounds{0,0,0,0,90,80,60,100};
    void *idx = orbit_index(scope,"",bounds);
    auto count = [&](int days,int64_t minimum) {
        OrbitEntry out{};
        auto handle = orbit_project(idx,OrbitDirectoryFiles,days,minimum,0,nullptr,nullptr,&out);
        assert(handle);
        auto n = out.size;
        orbit_release(handle);
        return n;
    };
    assert(count(1,1'000'000)==1 && count(7,1'000'000)==2 && count(30,1'000'000)==3);
    assert(count(1,0)==3 && count(7,0)==4 && count(30,0)==5);
    assert(count(30,1'000'001)==0);
    orbit_index_release(idx);
}
