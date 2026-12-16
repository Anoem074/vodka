use crate::hardware::Hardware;
#[cfg(test)]
#[path = "../linux/hardware.rs"]
mod linux_tests;
pub fn detect() -> Hardware {
    use windows::{
        Wdk::System::SystemServices::RtlGetVersion,
        Win32::{
            Graphics::Dxgi::{
                CreateDXGIFactory1, DXGI_ADAPTER_FLAG_SOFTWARE,
                DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IDXGIAdapter1, IDXGIDevice, IDXGIFactory1,
                IDXGIFactory6,
            },
            System::SystemInformation::OSVERSIONINFOW,
        },
        core::Interface,
    };

    let mut version = OSVERSIONINFOW {
        dwOSVersionInfoSize: std::mem::size_of::<OSVERSIONINFOW>() as u32,
        ..Default::default()
    };
    // DXGI fills the adapter descriptor and ntdll fills the sized version structure.
    let adapter = unsafe {
        CreateDXGIFactory1::<IDXGIFactory1>()
            .ok()
            .and_then(|factory| {
                let preferred = factory.cast::<IDXGIFactory6>().ok();
                (0..)
                    .map_while(|index| {
                        preferred
                            .as_ref()
                            .map_or_else(
                                || factory.EnumAdapters1(index),
                                |factory| {
                                    factory.EnumAdapterByGpuPreference::<IDXGIAdapter1>(
                                        index,
                                        DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,
                                    )
                                },
                            )
                            .ok()
                    })
                    .filter_map(|adapter| adapter.GetDesc1().ok().map(|desc| (adapter, desc)))
                    .find(|(_, desc)| {
                        desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 == 0
                            && (desc.DedicatedVideoMemory > 0
                                || matches!(desc.VendorId, 0x10de | 0x1002 | 0x8086))
                    })
            })
    };
    let os = if unsafe { RtlGetVersion(&mut version) }.is_ok() {
        let name = if version.dwBuildNumber >= 22000 {
            "Windows 11"
        } else {
            "Windows"
        };
        format!(
            "{name} · {}.{}.{}",
            version.dwMajorVersion, version.dwMinorVersion, version.dwBuildNumber
        )
    } else {
        "Windows".into()
    };
    // Query the same adapter we name, including on hybrid systems.
    let driver = adapter.as_ref().and_then(|(device, desc)| {
        let version = unsafe { device.CheckInterfaceSupport(&IDXGIDevice::IID) }
            .ok().map(|version| version as u64).filter(|&version| version != 0);
        version.map(|version| driver_version(desc.VendorId, version)).or_else(|| {
            (desc.VendorId == 0x8086)
                .then(|| intel_driver_version(desc.DeviceId, desc.SubSysId, desc.Revision))
                .flatten()
        })
    });
    let adapter = adapter.map(|(_, desc)| desc);
    let gpu = adapter.as_ref().map(|desc| {
        String::from_utf16_lossy(&desc.Description)
            .trim_end_matches('\0')
            .to_owned()
    });
    Hardware {
        driver,
        arch: crate::hardware::architecture(gpu.as_deref()),
        gpu,
        vendor_id: adapter.as_ref().map(|desc| desc.VendorId),
        vram_bytes: adapter.map(|desc| desc.DedicatedVideoMemory),
        logical_cores: std::thread::available_parallelism().map_or(1, usize::from),
        os,
    }
}

const DISPLAY_CLASS: &str =
    r"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}";

fn intel_driver_version(device: u32, subsystem: u32, revision: u32) -> Option<String> {
    use super::checks::{parse_reg_value, reg_value, run};
    let text = run("reg.exe", &["query", DISPLAY_CLASS, "/s", "/v", "MatchingDeviceId"])?;
    let identity = format!(r"PCI\VEN_8086&DEV_{device:04X}&SUBSYS_{subsystem:08X}");
    let revision = format!("&REV_{revision:02X}");
    let mut keys = Vec::new();
    let mut key = None;
    for line in text.lines() {
        let line = line.trim();
        if let Some(suffix) = line.strip_prefix(DISPLAY_CLASS).and_then(|s| s.strip_prefix('\\')) {
            key = (suffix.len() == 4 && suffix.bytes().all(|b| b.is_ascii_digit())).then_some(line);
        } else if line.starts_with("HKEY_") {
            key = None;
        } else if let Some(value) = parse_reg_value(line, "MatchingDeviceId")
            && let Some(suffix) = value.to_ascii_uppercase().strip_prefix(&identity)
            && (suffix.is_empty() || suffix == revision)
            && let Some(key) = key
        {
            keys.push(key);
        }
    }
    // Older entries may coexist with the current one. Report the package
    // version only when every exact match returns the same valid number.
    let mut versions = keys.into_iter().map(|key| reg_value(key, "DriverVersion").filter(|v| valid_driver_version(v)));
    let version = versions.next()??;
    versions.all(|other| other.as_deref() == Some(&version)).then_some(version)
}

fn valid_driver_version(value: &str) -> bool {
    value.split('.').count() == 4 && value.split('.').all(|field| {
        !field.is_empty() && field.bytes().all(|b| b.is_ascii_digit()) && field.parse::<u16>().is_ok()
    })
}

#[cfg(any(windows, test))]
fn driver_version(vendor: u32, version: u64) -> String {
    if vendor == 0x10de {
        let (major, minor) = crate::pcsetup::nvidia_version(version);
        return format!("{major}.{minor:02}");
    }
    let [a, b, c, d] = [48, 32, 16, 0].map(|shift| (version >> shift) & 0xffffu64);
    format!("UMD {a}.{b}.{c}.{d}")
}

#[test]
fn only_nvidia_uses_marketing_driver_numbers() {
    let version = (32u64 << 48) | (15 << 16) | 7216;
    assert_eq!(driver_version(0x10de, version), "572.16");
    assert_eq!(driver_version(0x1002, version), "UMD 32.0.15.7216");
}

#[test]
fn installed_driver_version_requires_four_numeric_components() {
    assert!(valid_driver_version("32.0.101.9261"));
    for value in ["32.0.101", "32.0.101.65536", "32.0.101.+1", "32.0.101."] {
        assert!(!valid_driver_version(value));
    }
}

#[test]
#[ignore = "requires the local Intel Arc B580"]
fn intel_b580_display_driver_is_reported() {
    let expected = intel_driver_version(0xe20b, 0x60201849, 0).expect("B580 display driver");
    let hardware = detect();
    assert_eq!(hardware.vendor_id, Some(0x8086));
    assert!(hardware.driver.as_deref().is_some_and(|version| version.ends_with(&expected)));
    eprintln!("Intel driver {}", hardware.driver.unwrap());
}
