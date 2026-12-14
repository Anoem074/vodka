#[path = "../mapping.rs"]
mod mapping;

#[test]
fn mapping_tracks_format_and_new_modules_but_not_unrelated_releases() {
    use std::fs;
    let temp = std::env::temp_dir().join(format!(
        "vodka-mapping-{}-{:?}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let root = temp.join("crates/larp-gpu");
    for dir in [
        "larp-gpu/src/pipeline",
        "larp-gpu/src/descriptor",
        "larp-formats/src",
        "larp-pipeline/src",
        "larp-shader/src",
    ] {
        fs::create_dir_all(temp.join("crates").join(dir)).unwrap();
    }
    for file in [
        "pipeline",
        "shader_cache",
        "shader_replace",
        "resource",
        "root",
        "rootsize",
        "sampler",
        "descriptor/host",
        "host",
        "indirect",
    ] {
        fs::write(root.join(format!("src/{file}.rs")), b"baseline").unwrap();
    }
    let hash = || mapping::fingerprint(&root);
    let initial = hash();
    for file in ["vodka.exe", "src/list.rs", "src/pipeline/manifest.rs"] {
        fs::write(root.join(file), b"release stamp").unwrap();
        assert_eq!(initial, hash());
    }
    fs::write(root.join("src/resource.rs"), b"new target_format").unwrap();
    let changed = hash();
    assert_ne!(initial, changed);
    fs::write(
        temp.join("crates/larp-shader/src/manifest.rs"),
        b"new module",
    )
    .unwrap();
    assert_ne!(changed, hash());
    fs::remove_dir_all(temp).unwrap();
}
