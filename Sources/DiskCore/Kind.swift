import Foundation

/// What a file is, in terms a person cares about. Raw values index into `KindTotals`.
public enum Kind: UInt8, CaseIterable, Codable, Sendable {
    case video, image, audio, document, code, dependency, build, git, data, archive, app, other

    public var title: String {
        switch self {
        case .video: "Video"
        case .image: "Images"
        case .audio: "Audio"
        case .document: "Documents"
        case .code: "Code & text"
        case .dependency: "Installed packages"
        case .build: "Build files & caches"
        case .git: "Git history"
        case .data: "Databases & AI models"
        case .archive: "Archives & disk images"
        case .app: "Apps & binaries"
        case .other: "Other"
        }
    }

    static let byExtension: [String: Kind] = {
        var m: [String: Kind] = [:]
        func add(_ k: Kind, _ s: String) { for e in s.split(separator: " ") { m[String(e)] = k } }
        add(.video, "mp4 mov m4v mkv avi webm mxf mts m2ts mpg mpeg wmv flv prores r3d braw 3gp ogv")
        add(.image, "png jpg jpeg heic heif gif webp tif tiff bmp svg ico icns psd ai eps raw cr2 cr3 nef arw dng exr hdr avif jxl tga xcf sketch fig blend kra dds")
        add(.audio, "mp3 wav aac m4a flac ogg aif aiff opus caf mid midi wma")
        add(.document, "pdf doc docx xls xlsx ppt pptx key pages numbers rtf odt epub mobi txt md csv tsv tex")
        add(.code, "swift js jsx ts tsx mjs cjs py rb go rs c h cc cpp hpp m mm java kt cs php html htm css scss sass less json yaml yml toml xml sh zsh bash lua sql ipynb vue svelte astro r jl ex exs erl hs ml scala dart gradle cmake plist lock ini cfg conf log")
        add(.data, "db sqlite sqlite3 db-wal parquet arrow feather safetensors gguf ggml bin onnx pt pth ckpt h5 hdf5 npy npz pkl pickle mlmodel mlmodelc weights tflite realm mdb dump rdb jsonl ndjson")
        add(.archive, "zip tar gz tgz bz2 xz zst 7z rar dmg iso pkg xip jar war whl deb rpm img qcow2 vmdk vdi hdd hds")
        add(.app, "dylib so a o rlib rmeta exe dll framework node wasm class pyc car nib")
        return m
    }()

    static func of(name: String, context: Context) -> Kind {
        switch context {
        case .dependency: return .dependency
        case .build: return .build
        case .git: return .git
        case .app: return .app
        case .none: break
        }
        guard let dot = name.utf8.lastIndex(of: UInt8(ascii: ".")), dot != name.utf8.startIndex else { return .other }
        let ext = name[name.index(after: dot)...]
        guard ext.utf8.count <= 12 else { return .other }
        return byExtension[ext.lowercased()] ?? .other
    }

    /// Context a folder imposes on everything below it.
    enum Context: UInt8 { case none, dependency, build, git, app }

    static func context(dir name: String, siblings: Set<String>?, inherited: Context) -> Context {
        if inherited != .none { return inherited }
        switch name {
        case ".git": return .git
        case "node_modules", "site-packages", ".venv", "Pods", "bower_components", ".pnpm-store": return .dependency
        case "venv", "env": return .none // resolved by site-packages inside
        case "__pycache__", ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".pytest_cache", ".mypy_cache",
             ".ruff_cache", ".gradle", "DerivedData", "Caches", ".cache", "_cacache", "_npx", ".angular":
            return .build
        case ".build": return siblings?.contains("Package.swift") == true ? .build : .none
        case "target": return siblings?.contains("Cargo.toml") == true ? .build : .none
        default:
            if name.hasSuffix(".app") || name.hasSuffix(".framework") { return .app }
            return .none
        }
    }
}

public typealias KindTotals = SIMD16<Int64>
