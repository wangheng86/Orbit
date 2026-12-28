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
}
