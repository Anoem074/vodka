use std::path::{Path, PathBuf};

/// A portable, source-based identity for title-pipeline to host-PSO mappings.
/// The executable contains a per-build timestamp, so hashing the PE makes an
/// otherwise compatible release discard its warm manifest on every update.
/// These inputs cover shader translation and construction of the host PSO
/// descriptions; runtime adapter, D3D12 module, settings and environment
/// identities remain part of the manifest key in `pipeline/manifest.rs`.
pub fn fingerprint(crate_root: &Path) -> blake3::Hash {
    let workspace = crate_root
        .parent()
        .and_then(Path::parent)
        .expect("workspace root");
    let mut files = vec![
        crate_root.join("src/pipeline.rs"),
        crate_root.join("src/shader_cache.rs"),
        crate_root.join("src/shader_replace.rs"),
        crate_root.join("src/resource.rs"),
        crate_root.join("src/root.rs"),
        crate_root.join("src/rootsize.rs"),
        crate_root.join("src/sampler.rs"),
        crate_root.join("src/descriptor/host.rs"),
        crate_root.join("src/host.rs"),
        crate_root.join("src/indirect.rs"),
    ];
    collect_mapping_sources(&crate_root.join("src/pipeline"), &mut files);
    collect_mapping_sources(&workspace.join("crates/larp-shader/src"), &mut files);
    for tree in ["larp-formats", "larp-pipeline"] {
        collect_mapping_sources(&workspace.join("crates").join(tree).join("src"), &mut files);
    }
    files.sort();
    files.dedup();

    let mut hash = blake3::Hasher::new();
    hash.update(b"VODKA-PIPELINE-MAPPING-SOURCES-v1\0");
    for path in files {
        println!("cargo:rerun-if-changed={}", path.display());
        let relative = path
            .strip_prefix(workspace)
            .expect("mapping source inside workspace");
        let name = relative.to_string_lossy().replace('\\', "/");
        let bytes =
            std::fs::read(&path).unwrap_or_else(|e| panic!("reading {}: {e}", path.display()));
        hash.update(&(name.len() as u64).to_le_bytes());
        hash.update(name.as_bytes());
        hash.update(&(bytes.len() as u64).to_le_bytes());
        hash.update(&bytes);
    }
    hash.finalize()
}

fn collect_mapping_sources(root: &Path, files: &mut Vec<PathBuf>) {
    println!("cargo:rerun-if-changed={}", root.display());
    let mut entries = std::fs::read_dir(root)
        .unwrap_or_else(|e| panic!("reading {}: {e}", root.display()))
        .map(|entry| {
            entry
                .unwrap_or_else(|e| panic!("reading source entry: {e}"))
                .path()
        })
        .collect::<Vec<_>>();
    entries.sort();
    for path in entries {
        if path.is_dir() {
            collect_mapping_sources(&path, files);
        } else if path.extension().is_some_and(|ext| ext == "rs")
            && !path.ends_with("larp-gpu/src/pipeline/manifest.rs")
        {
            files.push(path);
        }
    }
}
