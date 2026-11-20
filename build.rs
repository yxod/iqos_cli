// macOS kills command-line tools that use Bluetooth without a usage description,
// so embed an Info.plist into the binary.
fn main() {
    println!("cargo:rerun-if-changed=packaging/macos/cli-Info.plist");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let plist = std::path::Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("packaging/macos/cli-Info.plist");
        println!("cargo:rustc-link-arg=-Wl,-sectcreate,__TEXT,__info_plist,{}", plist.display());
    }
}
