# MufiZ v{VERSION} Release

🚀 **New Release Available!**

## 📦 Release Artifacts

This release includes several distribution formats:

### Standard Packages
- **ZIP Archives** - Cross-platform binaries for all supported targets
- **Debian Packages (.deb)** - For Debian/Ubuntu Linux distributions
- **RPM Packages (.rpm)** - For RedHat/Fedora/CentOS distributions

### WebAssembly Package
- **mufiz-wasm-{VERSION}.zip** contains the WASI interpreter and usage instructions.

## 🎯 What's New

### Features
- {LIST_NEW_FEATURES}

### Improvements
- {LIST_IMPROVEMENTS}

### Bug Fixes
- {LIST_BUG_FIXES}

## 📚 Documentation

- **[Main Documentation](README.md)** - Language reference and getting started

## 🚀 Quick Start

### Native Binary
```bash
# Download and extract for your platform
unzip mufiz_{VERSION}_{your-target}.zip
cd bin
./mufiz --help
```

### WebAssembly
```bash
unzip mufiz-wasm-{VERSION}.zip
cd wasm
wasmtime run --dir . mufiz.wasm -r main.mufi
```

## 📊 Supported Platforms

### Native Binaries
- Linux (x86_64, x86, aarch64, arm, riscv64, mips*)
- macOS (x86_64, aarch64)
- Windows (x86_64, x86)

### WebAssembly
- WASI Preview 1 hosts such as Wasmtime and Node.js

## 🔐 Checksums

See `ARTIFACTS.md` in the release for SHA256 checksums of all packages.

## ⚙️ Build Information

- **Zig Version:** 0.17.1
- **Optimization:** ReleaseFast for native release targets
- **Testing:** All test suite tests passed ✅

## 📝 Installation Guide

### Linux (Debian/Ubuntu)
```bash
# Download the .deb package
wget https://github.com/mustafif/MufiZ/releases/download/v{VERSION}/mufiz_{VERSION}_amd64.deb
sudo dpkg -i mufiz_{VERSION}_amd64.deb
```

### Linux (RHEL/Fedora/CentOS)
```bash
# Download the .rpm package
wget https://github.com/mustafif/MufiZ/releases/download/v{VERSION}/mufiz-{VERSION}-1.x86_64.rpm
sudo rpm -i mufiz-{VERSION}-1.x86_64.rpm
```

### macOS
```bash
# Download and extract
unzip mufiz_{VERSION}_aarch64-macos.zip
cd bin
sudo cp mufiz /usr/local/bin/
```

### Windows
```bash
# Download and extract
unzip mufiz_{VERSION}_x86_64-windows.zip
# Add bin directory to PATH
```

## 🔗 Links

- **GitHub Repository:** https://github.com/mustafif/MufiZ
- **Documentation:** https://github.com/mustafif/MufiZ/blob/main/README.md
- **Issue Tracker:** https://github.com/mustafif/MufiZ/issues
- **Discussions:** https://github.com/mustafif/MufiZ/discussions

## 📧 Feedback

We'd love to hear from you! Please:
- Report bugs via [GitHub Issues](https://github.com/mustafif/MufiZ/issues)
- Discuss features in [GitHub Discussions](https://github.com/mustafif/MufiZ/discussions)
- Contribute via Pull Requests

## 🙏 Acknowledgments

Thank you to all contributors and users who helped make this release possible!

## 📄 License

MufiZ is released under {LICENSE}. See LICENSE file for details.

---

**Download Now:** [MufiZ v{VERSION}](https://github.com/mustafif/MufiZ/releases/tag/v{VERSION})