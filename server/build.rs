// The web app is embedded in the binary. Make sure the folder exists, so the
// server also builds (without a web app) before the web app has been built.
fn main() {
    let dist = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../app-web/dist");
    std::fs::create_dir_all(&dist).expect("create app-web/dist");
    println!("cargo:rerun-if-changed=../app-web/dist");
}
