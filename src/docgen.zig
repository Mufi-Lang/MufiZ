const markdown = @import("docgen/markdown.zig");
const system = @import("system.zig");

/// MufiZ Documentation Generator
/// Generates HTML documentation for MufiZ projects similar to cargo doc and zig doc
const std = @import("std");
const fs = std.fs;
const mem = std.mem;

pub const DocGenError = error{
    FileSystemError,
    ParseError,
    WriteError,
    InvalidProject,
};

pub const DocComment = struct {
    text: []const u8,
    line: usize,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *DocComment) void {
        self.allocator.free(self.text);
    }
};

pub const FunctionDoc = struct {
    name: []const u8,
    params: []const []const u8,
    return_type: ?[]const u8,
    doc_comment: ?[]const u8,
    line: usize,
    is_pub: bool,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *FunctionDoc) void {
        self.allocator.free(self.name);
        for (self.params) |param| {
            self.allocator.free(param);
        }
        self.allocator.free(self.params);
        if (self.return_type) |rt| {
            self.allocator.free(rt);
        }
        if (self.doc_comment) |dc| {
            self.allocator.free(dc);
        }
    }
};

pub const ClassDoc = struct {
    name: []const u8,
    doc_comment: ?[]const u8,
    methods: []FunctionDoc,
    line: usize,
    is_pub: bool,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *ClassDoc) void {
        self.allocator.free(self.name);
        if (self.doc_comment) |dc| {
            self.allocator.free(dc);
        }
        for (self.methods) |*method| {
            method.deinit();
        }
        self.allocator.free(self.methods);
    }
};

pub const ModuleDoc = struct {
    name: []const u8,
    path: []const u8,
    doc_comment: ?[]const u8,
    functions: []FunctionDoc,
    classes: []ClassDoc,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *ModuleDoc) void {
        self.allocator.free(self.name);
        self.allocator.free(self.path);
        if (self.doc_comment) |dc| {
            self.allocator.free(dc);
        }
        for (self.functions) |*func| {
            func.deinit();
        }
        self.allocator.free(self.functions);
        for (self.classes) |*class| {
            class.deinit();
        }
        self.allocator.free(self.classes);
    }
};

pub const DocGenerator = struct {
    allocator: std.mem.Allocator,
    project_name: []const u8,
    output_dir: []const u8,
    modules: std.ArrayList(ModuleDoc),
    index_description: []const u8 = "MufiZ project documentation",
    compiler_version: []const u8 = "",
    compiler_url: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, project_name: []const u8, output_dir: []const u8) !DocGenerator {
        return DocGenerator{
            .allocator = allocator,
            .project_name = try allocator.dupe(u8, project_name),
            .output_dir = try allocator.dupe(u8, output_dir),
            .modules = std.ArrayList(ModuleDoc).initCapacity(allocator, 0) catch unreachable,
        };
    }

    pub fn deinit(self: *DocGenerator) void {
        self.allocator.free(self.project_name);
        self.allocator.free(self.output_dir);
        for (self.modules.items) |*module| {
            module.deinit();
        }
        self.modules.deinit(self.allocator);
    }

    /// Scan a directory for .mufi files and parse them
    pub fn scanDirectory(self: *DocGenerator, dir_path: []const u8) !void {
        var dir = try std.Io.Dir.cwd().openDir(system.global_io, dir_path, .{ .iterate = true });
        defer dir.close(system.global_io);

        var walker = try dir.walk(self.allocator);
        defer walker.deinit();

        while (try walker.next(system.global_io)) |entry| {
            if (entry.kind == .file) {
                if (std.mem.endsWith(u8, entry.path, ".mufi")) {
                    const full_path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ dir_path, entry.path });
                    defer self.allocator.free(full_path);

                    try self.parseFile(full_path, entry.path);
                }
            }
        }
    }

    /// Parse a single .mufi file and extract documentation
    fn parseFile(self: *DocGenerator, file_path: []const u8, relative_path: []const u8) !void {
        const content = try std.Io.Dir.cwd().readFileAlloc(
            system.global_io,
            file_path,
            self.allocator,
            .limited(10 * 1024 * 1024),
        );
        defer self.allocator.free(content);

        var module = ModuleDoc{
            .name = try self.allocator.dupe(u8, relative_path),
            .path = try self.allocator.dupe(u8, file_path),
            .doc_comment = null,
            .functions = &[_]FunctionDoc{},
            .classes = &[_]ClassDoc{},
            .allocator = self.allocator,
        };

        var functions = std.ArrayList(FunctionDoc).initCapacity(self.allocator, 0) catch unreachable;
        var classes = std.ArrayList(ClassDoc).initCapacity(self.allocator, 0) catch unreachable;

        var lines = std.mem.splitScalar(u8, content, '\n');
        var line_num: usize = 1;
        var pending_doc_comment: ?[]const u8 = null;
        defer if (pending_doc_comment) |comment| self.allocator.free(comment);
        var module_doc_captured = false;

        while (lines.next()) |line| : (line_num += 1) {
            const trimmed = std.mem.trim(u8, line, " \t\r");

            // Strip the delimiter and one conventional space, preserving Markdown indentation.
            const doc_line = std.mem.trimStart(u8, std.mem.trimEnd(u8, line, "\r"), " \t");
            if (std.mem.startsWith(u8, doc_line, "//!")) {
                try self.appendDocLine(&module.doc_comment, doc_line[3..]);
                module_doc_captured = true;
                continue;
            }
            if (std.mem.startsWith(u8, doc_line, "///")) {
                try self.appendDocLine(&pending_doc_comment, doc_line[3..]);
                continue;
            }

            // Check for optional "pub" visibility modifier
            var is_pub = false;
            var decl_start = trimmed;
            if (std.mem.startsWith(u8, trimmed, "pub ")) {
                is_pub = true;
                decl_start = std.mem.trimStart(u8, trimmed[4..], " \t");
            }

            // Check for function definitions
            if (std.mem.startsWith(u8, decl_start, "fun ") or std.mem.startsWith(u8, decl_start, "fn ")) {
                var func_doc = try self.parseFunction(decl_start, line_num, pending_doc_comment);
                func_doc.is_pub = is_pub;
                pending_doc_comment = null;
                errdefer func_doc.deinit();
                try functions.append(self.allocator, func_doc);
                continue;
            }

            // Check for class definitions
            if (std.mem.startsWith(u8, decl_start, "class ")) {
                var class_doc = try self.parseClass(decl_start, line_num, pending_doc_comment);
                class_doc.is_pub = is_pub;
                pending_doc_comment = null;
                errdefer class_doc.deinit();
                try classes.append(self.allocator, class_doc);
                continue;
            }

            // Empty line after doc comment becomes module doc (before any declarations)
            if (trimmed.len == 0 and !module_doc_captured and pending_doc_comment != null) {
                module.doc_comment = pending_doc_comment;
                pending_doc_comment = null;
                module_doc_captured = true;
                continue;
            }

            // If line is not empty and not a continuation, clear pending doc
            if (trimmed.len > 0 and !std.mem.startsWith(u8, trimmed, "///")) {
                if (pending_doc_comment) |dc| {
                    self.allocator.free(dc);
                    pending_doc_comment = null;
                }
            }
        }

        module.functions = try functions.toOwnedSlice(self.allocator);
        module.classes = try classes.toOwnedSlice(self.allocator);

        try self.modules.append(self.allocator, module);
    }

    fn appendDocLine(self: *DocGenerator, comment: *?[]const u8, raw: []const u8) !void {
        const line = if (raw.len != 0 and raw[0] == ' ') raw[1..] else raw;
        if (comment.*) |previous| {
            comment.* = try std.fmt.allocPrint(self.allocator, "{s}\n{s}", .{ previous, line });
            self.allocator.free(previous);
        } else {
            comment.* = try self.allocator.dupe(u8, line);
        }
    }

    fn writeMarkdown(self: *DocGenerator, file: std.Io.File, text: []const u8, inline_only: bool) !void {
        const html = try (if (inline_only) markdown.renderInline(self.allocator, text) else markdown.render(self.allocator, text));
        defer self.allocator.free(html);
        try file.writeStreamingAll(system.global_io, html);
    }

    fn parseFunction(self: *DocGenerator, line: []const u8, line_num: usize, doc_comment: ?[]const u8) !FunctionDoc {
        // Parse: fun name(params) or fn name(params)
        const start_idx = if (std.mem.startsWith(u8, line, "fun ")) @as(usize, 4) else @as(usize, 3);
        const after_keyword = line[start_idx..];

        var name_end: usize = 0;
        while (name_end < after_keyword.len and after_keyword[name_end] != '(') : (name_end += 1) {}

        const name = std.mem.trim(u8, after_keyword[0..name_end], " \t");

        // Extract parameters between parentheses
        var params = std.ArrayList([]const u8).initCapacity(self.allocator, 0) catch unreachable;
        if (std.mem.indexOf(u8, after_keyword, "(")) |paren_start| {
            if (std.mem.indexOf(u8, after_keyword[paren_start..], ")")) |paren_len| {
                const params_str = std.mem.trim(u8, after_keyword[paren_start + 1 .. paren_start + paren_len], " \t");
                if (params_str.len > 0) {
                    var param_iter = std.mem.splitScalar(u8, params_str, ',');
                    while (param_iter.next()) |param| {
                        const trimmed_param = std.mem.trim(u8, param, " \t");
                        if (trimmed_param.len > 0) {
                            try params.append(self.allocator, try self.allocator.dupe(u8, trimmed_param));
                        }
                    }
                }
            }
        }

        return FunctionDoc{
            .name = try self.allocator.dupe(u8, name),
            .params = try params.toOwnedSlice(self.allocator),
            .return_type = null,
            .doc_comment = doc_comment,
            .line = line_num,
            .is_pub = false,
            .allocator = self.allocator,
        };
    }

    fn parseClass(self: *DocGenerator, line: []const u8, line_num: usize, doc_comment: ?[]const u8) !ClassDoc {
        // Simple parser: class Name
        const after_keyword = std.mem.trim(u8, line[6..], " \t");

        var name_end: usize = 0;
        while (name_end < after_keyword.len and
            after_keyword[name_end] != ' ' and
            after_keyword[name_end] != '{' and
            after_keyword[name_end] != '<') : (name_end += 1)
        {}

        const name = after_keyword[0..name_end];

        return ClassDoc{
            .name = try self.allocator.dupe(u8, name),
            .doc_comment = doc_comment,
            .methods = &[_]FunctionDoc{},
            .line = line_num,
            .is_pub = false,
            .allocator = self.allocator,
        };
    }

    /// Generate documentation
    pub fn generate(self: *DocGenerator, compiler_version: ?[]const u8, compiler_wasm_path: ?[]const u8) !void {
        // Create output directory
        std.Io.Dir.cwd().createDirPath(system.global_io, self.output_dir) catch |err| {
            if (err != error.PathAlreadyExists) return err;
        };

        if (compiler_version) |version| {
            self.compiler_version = version;
            self.compiler_url = try self.generateExampleAssets(compiler_wasm_path);
        }
        defer {
            if (self.compiler_url) |url| self.allocator.free(url);
            self.compiler_url = null;
        }

        // Generate index.html
        try self.generateIndex();

        // Generate individual module pages
        for (self.modules.items) |module| {
            try self.generateModulePage(module);
        }

        // Generate stylesheet
        try self.generateStylesheet();
        try self.generateThemeScript();

        // Generate search data (JSON)
        try self.generateSearchData();

    }

    fn generateIndex(self: *DocGenerator) !void {
        const index_path = try std.fmt.allocPrint(self.allocator, "{s}/index.html", .{self.output_dir});
        defer self.allocator.free(index_path);

        const file = try std.Io.Dir.cwd().createFile(system.global_io, index_path, .{});
        defer file.close(system.global_io);

        try file.writeStreamingAll(system.global_io, 
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\    <meta charset="UTF-8">
            \\    <meta name="viewport" content="width=device-width, initial-scale=1.0">
            \\    <title>
        );
        const title = try std.fmt.allocPrint(self.allocator, "{s} - Documentation</title>\n", .{self.project_name});
        defer self.allocator.free(title);
        try file.writeStreamingAll(system.global_io, title);
        try file.writeStreamingAll(system.global_io, 
            \\    <script src="theme.js"></script>
            \\    <link rel="stylesheet" href="style.css">
            \\</head>
            \\<body>
            \\    <header class="header">
            \\        <div class="header-content">
            \\            <div class="header-left">
            \\                <a href="index.html" class="doc-brand" aria-label="Documentation home"></a>
            \\                <h1 class="project-name">
        );
        const h1 = try std.fmt.allocPrint(self.allocator, "{s}</h1>\n", .{self.project_name});
        defer self.allocator.free(h1);
        try file.writeStreamingAll(system.global_io, h1);
        try file.writeStreamingAll(system.global_io, 
            \\                <span class="header-divider">|</span>
            \\                <span class="header-version">Documentation</span>
            \\            </div>
            \\            <div class="header-right">
            \\                <input type="text" id="search" class="search-input" aria-label="Search documentation" placeholder="Search modules..." />
            \\                <button type="button" class="theme-toggle" aria-label="Dark mode" aria-pressed="false" hidden>
            \\                    <span aria-hidden="true" class="theme-icon"></span>
            \\                </button>
            \\            </div>
            \\        </div>
            \\    </header>
            \\    <nav class="sidebar">
            \\        <div class="sidebar-section">
            \\            <h3>Modules</h3>
            \\            <ul class="module-list">
            \\
        );

        // List all modules
        for (self.modules.items) |module| {
            const module_file = try self.getModuleFileName(module.name);
            defer self.allocator.free(module_file);
            const li = try std.fmt.allocPrint(self.allocator, "                <li><a href=\"{s}\">{s}</a></li>\n", .{ module_file, module.name });
            defer self.allocator.free(li);
            try file.writeStreamingAll(system.global_io, li);
        }

        try file.writeStreamingAll(system.global_io, 
            \\            </ul>
            \\        </div>
            \\    </nav>
            \\    <main class="content">
            \\        <div class="main-content">
            \\            <div class="page-header">
            \\                <h1>
        );
        const main_h1 = try std.fmt.allocPrint(self.allocator, "{s}</h1>\n", .{self.project_name});
        defer self.allocator.free(main_h1);
        try file.writeStreamingAll(system.global_io, main_h1);
        try file.writeStreamingAll(system.global_io, "                <p class=\"page-description\">");
        try self.writeMarkdown(file, self.index_description, true);
        try file.writeStreamingAll(system.global_io, "</p>\n");
        try file.writeStreamingAll(system.global_io,
            \\            </div>
            \\
            \\            <section class="section">
            \\                <h2 class="section-title">Modules</h2>
            \\                <div class="item-table">
            \\
        );

        for (self.modules.items) |module| {
            const module_file = try self.getModuleFileName(module.name);
            defer self.allocator.free(module_file);

            try file.writeStreamingAll(system.global_io, "                    <div class=\"item-row\">\n");
            try file.writeStreamingAll(system.global_io, "                        <div class=\"item-name\">\n");
            const a_tag = try std.fmt.allocPrint(self.allocator, "                            <a href=\"{s}\">{s}</a>\n", .{ module_file, module.name });
            defer self.allocator.free(a_tag);
            try file.writeStreamingAll(system.global_io, a_tag);
            try file.writeStreamingAll(system.global_io, "                        </div>\n");
            try file.writeStreamingAll(system.global_io, "                        <div class=\"item-desc\">\n");
            if (module.doc_comment) |dc| {
                const first_line_end = std.mem.indexOfScalar(u8, dc, '\n') orelse dc.len;
                const preview = std.mem.trim(u8, dc[0..first_line_end], " \t");
                try self.writeMarkdown(file, preview, true);
            }
            try file.writeStreamingAll(system.global_io, "                        </div>\n");
            try file.writeStreamingAll(system.global_io, "                    </div>\n");
        }

        try file.writeStreamingAll(system.global_io, 
            \\                </div>
            \\            </section>
            \\        </div>
            \\    </main>
            \\    <footer class="brand-credit"><a href="https://github.com/Mufi-Lang/Branding">Mufi-lang branding</a> by the Mufi-lang project · <a href="https://creativecommons.org/licenses/by-sa/4.0/">CC BY-SA 4.0</a></footer>
            \\    <script src="search.js"></script>
            \\</body>
            \\</html>
            \\
        );
    }

    fn generateModulePage(self: *DocGenerator, module: ModuleDoc) !void {
        const module_file = try self.getModuleFileName(module.name);
        defer self.allocator.free(module_file);

        const file_path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.output_dir, module_file });
        defer self.allocator.free(file_path);

        const file = try std.Io.Dir.cwd().createFile(system.global_io, file_path, .{});
        defer file.close(system.global_io);

        // HTML header
        try file.writeStreamingAll(system.global_io, 
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\    <meta charset="UTF-8">
            \\    <meta name="viewport" content="width=device-width, initial-scale=1.0">
            \\    <title>
        );
        const mod_title = try std.fmt.allocPrint(self.allocator, "{s} - {s}</title>\n", .{ module.name, self.project_name });
        defer self.allocator.free(mod_title);
        try file.writeStreamingAll(system.global_io, mod_title);
        if (self.compiler_url) |url| {
            const example_tags = try std.fmt.allocPrint(self.allocator,
                "<meta name=\"mufiz-docs-compiler\" data-version=\"{s}\" content=\"{s}\">\n<script type=\"module\" src=\"examples.js\"></script>\n",
                .{ self.compiler_version, url });
            defer self.allocator.free(example_tags);
            try file.writeStreamingAll(system.global_io, example_tags);
        }
        try file.writeStreamingAll(system.global_io, 
            \\    <script src="theme.js"></script>
            \\    <link rel="stylesheet" href="style.css">
            \\</head>
            \\<body>
            \\    <header class="header">
            \\        <div class="header-content">
            \\            <div class="header-left">
            \\                <a href="index.html" class="doc-brand" aria-label="Documentation home"></a>
            \\                <h1 class="project-name">
        );
        const sidebar_h1 = try std.fmt.allocPrint(self.allocator, "{s}</h1>\n", .{self.project_name});
        defer self.allocator.free(sidebar_h1);
        try file.writeStreamingAll(system.global_io, sidebar_h1);
        try file.writeStreamingAll(system.global_io, 
            \\                <span class="header-divider">|</span>
            \\                <a href="index.html" class="breadcrumb">Documentation</a>
            \\                <span class="breadcrumb-sep">›</span>
            \\                <span class="breadcrumb-current">
        );
        const breadcrumb = try std.fmt.allocPrint(self.allocator, "{s}</span>\n", .{module.name});
        defer self.allocator.free(breadcrumb);
        try file.writeStreamingAll(system.global_io, breadcrumb);
        try file.writeStreamingAll(system.global_io, 
            \\            </div>
            \\            <div class="header-right">
            \\                <input type="text" id="search" class="search-input" aria-label="Search documentation" placeholder="Search..." />
            \\                <button type="button" class="theme-toggle" aria-label="Dark mode" aria-pressed="false" hidden>
            \\                    <span aria-hidden="true" class="theme-icon"></span>
            \\                </button>
            \\            </div>
            \\        </div>
            \\    </header>
            \\
        );
        try file.writeStreamingAll(system.global_io, 
            \\    <nav class="sidebar">
            \\        <div class="sidebar-section">
            \\            <h3>Modules</h3>
            \\            <ul class="module-list">
            \\
        );

        // Add all modules to sidebar
        for (self.modules.items) |mod| {
            const mod_file = try self.getModuleFileName(mod.name);
            defer self.allocator.free(mod_file);

            const is_current = mem.eql(u8, mod.name, module.name);
            const li_class = if (is_current) " class=\"active\"" else "";
            const li_start = try std.fmt.allocPrint(self.allocator, "                <li{s}><a href=\"{s}\">{s}</a></li>\n", .{ li_class, mod_file, mod.name });
            defer self.allocator.free(li_start);
            try file.writeStreamingAll(system.global_io, li_start);
        }

        try file.writeStreamingAll(system.global_io, 
            \\            </ul>
            \\        </div>
            \\
        );

        // Add quick navigation for current module
        if (module.functions.len > 0 or module.classes.len > 0) {
            try file.writeStreamingAll(system.global_io, 
                \\        <div class="sidebar-section">
                \\            <h3>On This Page</h3>
                \\            <ul class="module-list">
                \\
            );

            if (module.functions.len > 0) {
                try file.writeStreamingAll(system.global_io, "                <li class=\"sidebar-category\">Functions</li>\n");
                for (module.functions) |func| {
                    const func_link = try std.fmt.allocPrint(self.allocator, "                <li class=\"sidebar-item\"><a href=\"#fn-{s}\">{s}</a></li>\n", .{ func.name, func.name });
                    defer self.allocator.free(func_link);
                    try file.writeStreamingAll(system.global_io, func_link);
                }
            }

            if (module.classes.len > 0) {
                try file.writeStreamingAll(system.global_io, "                <li class=\"sidebar-category\">Classes</li>\n");
                for (module.classes) |class| {
                    const class_link = try std.fmt.allocPrint(self.allocator, "                <li class=\"sidebar-item\"><a href=\"#class-{s}\">{s}</a></li>\n", .{ class.name, class.name });
                    defer self.allocator.free(class_link);
                    try file.writeStreamingAll(system.global_io, class_link);
                }
            }

            try file.writeStreamingAll(system.global_io, 
                \\            </ul>
                \\        </div>
                \\
            );
        }

        try file.writeStreamingAll(system.global_io, 
            \\    </nav>
            \\    <main class="content">
            \\        <div class="main-content">
            \\            <div class="page-header">
            \\                <h1>
        );
        const mod_h1 = try std.fmt.allocPrint(self.allocator, "{s}</h1>\n", .{module.name});
        defer self.allocator.free(mod_h1);
        try file.writeStreamingAll(system.global_io, mod_h1);

        if (module.doc_comment) |dc| {
            try file.writeStreamingAll(system.global_io, "                <div class=\"module-doc doc-markdown\">\n");
            try self.writeMarkdown(file, dc, false);
            try file.writeStreamingAll(system.global_io, "                </div>\n");
        }

        try file.writeStreamingAll(system.global_io, "            </div>\n");

        // Functions section
        if (module.functions.len > 0) {
            try file.writeStreamingAll(system.global_io, 
                \\
                \\            <section class="section">
                \\                <h2 class="section-title">Functions</h2>
                \\                <div class="item-table">
                \\
            );

            for (module.functions) |func| {
                const func_id = try std.fmt.allocPrint(self.allocator, "                    <div class=\"item-row\" id=\"fn-{s}\">\n", .{func.name});
                defer self.allocator.free(func_id);
                try file.writeStreamingAll(system.global_io, func_id);
                try file.writeStreamingAll(system.global_io, "                        <div class=\"item-header\">\n");

                // Add visibility tag
                if (func.is_pub) {
                    try file.writeStreamingAll(system.global_io, "                            <span class=\"visibility public\">pub</span>\n");
                } else {
                    try file.writeStreamingAll(system.global_io, "                            <span class=\"visibility private\">priv</span>\n");
                }

                // Build function signature
                var signature = std.ArrayList(u8).initCapacity(self.allocator, 0) catch unreachable;
                defer signature.deinit(self.allocator);
                try signature.appendSlice(self.allocator, "fun ");
                try signature.appendSlice(self.allocator, func.name);
                try signature.append(self.allocator, '(');
                for (func.params, 0..) |param, i| {
                    if (i > 0) try signature.appendSlice(self.allocator, ", ");
                    try signature.appendSlice(self.allocator, param);
                }
                try signature.append(self.allocator, ')');
                if (func.return_type) |return_type| {
                    try signature.appendSlice(self.allocator, " -> ");
                    try signature.appendSlice(self.allocator, return_type);
                }

                const func_sig = try std.fmt.allocPrint(self.allocator, "                            <code class=\"signature\">{s}</code>\n", .{signature.items});
                defer self.allocator.free(func_sig);
                try file.writeStreamingAll(system.global_io, func_sig);
                try file.writeStreamingAll(system.global_io, "                        </div>\n");

                if (func.doc_comment) |dc| {
                    try file.writeStreamingAll(system.global_io, "                        <div class=\"item-desc doc-markdown\">\n");
                    try self.writeMarkdown(file, dc, false);
                    try file.writeStreamingAll(system.global_io, "                        </div>\n");
                }

                try file.writeStreamingAll(system.global_io, "                    </div>\n");
            }

            try file.writeStreamingAll(system.global_io, "                </div>\n");
            try file.writeStreamingAll(system.global_io, "            </section>\n");
        }

        // Classes section
        if (module.classes.len > 0) {
            try file.writeStreamingAll(system.global_io, 
                \\
                \\            <section class="section">
                \\                <h2 class="section-title">Classes</h2>
                \\                <div class="item-table">
                \\
            );

            for (module.classes) |class| {
                const class_id = try std.fmt.allocPrint(self.allocator, "                    <div class=\"item-row\" id=\"class-{s}\">\n", .{class.name});
                defer self.allocator.free(class_id);
                try file.writeStreamingAll(system.global_io, class_id);
                try file.writeStreamingAll(system.global_io, "                        <div class=\"item-header\">\n");

                // Add visibility tag
                if (class.is_pub) {
                    try file.writeStreamingAll(system.global_io, "                            <span class=\"visibility public\">pub</span>\n");
                } else {
                    try file.writeStreamingAll(system.global_io, "                            <span class=\"visibility private\">priv</span>\n");
                }

                const class_sig = try std.fmt.allocPrint(self.allocator, "                            <code class=\"signature\">class {s}</code>\n", .{class.name});
                defer self.allocator.free(class_sig);
                try file.writeStreamingAll(system.global_io, class_sig);
                try file.writeStreamingAll(system.global_io, "                        </div>\n");

                if (class.doc_comment) |dc| {
                    try file.writeStreamingAll(system.global_io, "                        <div class=\"item-desc doc-markdown\">\n");
                    try self.writeMarkdown(file, dc, false);
                    try file.writeStreamingAll(system.global_io, "                        </div>\n");
                }

                try file.writeStreamingAll(system.global_io, "                    </div>\n");
            }

            try file.writeStreamingAll(system.global_io, "                </div>\n");
            try file.writeStreamingAll(system.global_io, "            </section>\n");
        }

        try file.writeStreamingAll(system.global_io, 
            \\        </div>
            \\    </main>
            \\    <footer class="brand-credit"><a href="https://github.com/Mufi-Lang/Branding">Mufi-lang branding</a> by the Mufi-lang project · <a href="https://creativecommons.org/licenses/by-sa/4.0/">CC BY-SA 4.0</a></footer>
            \\    <script src="search.js"></script>
            \\</body>
            \\</html>
            \\
        );
    }

    fn generateStylesheet(self: *DocGenerator) !void {
        const css_path = try std.fmt.allocPrint(self.allocator, "{s}/style.css", .{self.output_dir});
        defer self.allocator.free(css_path);

        const file = try std.Io.Dir.cwd().createFile(system.global_io, css_path, .{});
        defer file.close(system.global_io);

        try file.writeStreamingAll(system.global_io, @embedFile("docgen/style.css"));
        try self.writeLogoRule(file, ".doc-brand", @embedFile("docgen/logo-light.svg"));
        try self.writeLogoRule(file, "[data-theme=\"dark\"] .doc-brand", @embedFile("docgen/logo-dark.svg"));
    }

    fn writeLogoRule(self: *DocGenerator, file: std.Io.File, selector: []const u8, svg: []const u8) !void {
        const encoder = std.base64.standard.Encoder;
        const encoded = try self.allocator.alloc(u8, encoder.calcSize(svg.len));
        defer self.allocator.free(encoded);
        _ = encoder.encode(encoded, svg);
        try file.writeStreamingAll(system.global_io, selector);
        try file.writeStreamingAll(system.global_io, " { background-image: url(\"data:image/svg+xml;base64,");
        try file.writeStreamingAll(system.global_io, encoded);
        try file.writeStreamingAll(system.global_io, "\"); }\n");
    }

    fn writeExampleAsset(self: *DocGenerator, name: []const u8, content: []const u8) !void {
        const path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.output_dir, name });
        defer self.allocator.free(path);
        const file = try std.Io.Dir.cwd().createFile(system.global_io, path, .{});
        defer file.close(system.global_io);
        try file.writeStreamingAll(system.global_io, content);
    }

    fn generateExampleAssets(self: *DocGenerator, wasm_path: ?[]const u8) ![]u8 {
        const cwd = std.Io.Dir.cwd();
        const vendor_dir = try std.fmt.allocPrint(self.allocator, "{s}/wasi", .{self.output_dir});
        defer self.allocator.free(vendor_dir);
        try cwd.createDirPath(system.global_io, vendor_dir);
        try self.writeExampleAsset("examples.js", @embedFile("docgen/examples.js"));
        try self.writeExampleAsset("example-worker.js", @embedFile("docgen/example-worker.js"));
        try self.writeExampleAsset("wasi/debug.js", @embedFile("docgen/wasi/debug.js"));
        try self.writeExampleAsset("wasi/fd.js", @embedFile("docgen/wasi/fd.js"));
        try self.writeExampleAsset("wasi/fs_mem.js", @embedFile("docgen/wasi/fs_mem.js"));
        try self.writeExampleAsset("wasi/wasi.js", @embedFile("docgen/wasi/wasi.js"));
        try self.writeExampleAsset("wasi/wasi_defs.js", @embedFile("docgen/wasi/wasi_defs.js"));
        try self.writeExampleAsset("wasi/LICENSE-APACHE", @embedFile("docgen/wasi/LICENSE-APACHE"));
        try self.writeExampleAsset("wasi/LICENSE-MIT", @embedFile("docgen/wasi/LICENSE-MIT"));

        if (try self.readCompilerWasm(wasm_path)) |binary| {
            defer self.allocator.free(binary);
            if (!std.mem.startsWith(u8, binary, "\x00asm")) return error.InvalidCompilerWasm;
            const name = try std.fmt.allocPrint(self.allocator, "mufiz-{s}.wasm", .{self.compiler_version});
            errdefer self.allocator.free(name);
            try self.writeExampleAsset(name, binary);
            return name;
        }
        return std.fmt.allocPrint(self.allocator, "https://studio.mufi-lang.org/compilers/{s}/mufiz.wasm", .{self.compiler_version});
    }

    fn readCompilerWasm(self: *DocGenerator, project_path: ?[]const u8) !?[]u8 {
        const cwd = std.Io.Dir.cwd();
        const limit: std.Io.Limit = .limited(64 * 1024 * 1024);
        if (project_path) |path|
            return try cwd.readFileAlloc(system.global_io, path, self.allocator, limit);

        const env = system.global_environ orelse return null;
        const home = env.get("HOME") orelse env.get("USERPROFILE") orelse return null;
        if (home.len == 0) return null;
        const path = try std.fs.path.join(self.allocator, &.{ home, ".mufiz", "compilers", self.compiler_version, "mufiz.wasm" });
        defer self.allocator.free(path);

        return cwd.readFileAlloc(system.global_io, path, self.allocator, limit) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
    }

    fn generateThemeScript(self: *DocGenerator) !void {
        const path = try std.fmt.allocPrint(self.allocator, "{s}/theme.js", .{self.output_dir});
        defer self.allocator.free(path);
        const file = try std.Io.Dir.cwd().createFile(system.global_io, path, .{});
        defer file.close(system.global_io);
        try file.writeStreamingAll(system.global_io, @embedFile("docgen/theme.js"));
    }

    fn generateSearchData(self: *DocGenerator) !void {
        const js_path = try std.fmt.allocPrint(self.allocator, "{s}/search.js", .{self.output_dir});
        defer self.allocator.free(js_path);

        const file = try std.Io.Dir.cwd().createFile(system.global_io, js_path, .{});
        defer file.close(system.global_io);

        try file.writeStreamingAll(system.global_io, 
            \\// Enhanced search functionality
            \\document.addEventListener('DOMContentLoaded', function() {
            \\    const searchInput = document.getElementById('search');
            \\    if (!searchInput) return;
            \\
            \\    searchInput.addEventListener('input', function(e) {
            \\        const query = e.target.value.toLowerCase().trim();
            \\
            \\        // Search in sidebar modules
            \\        const moduleLinks = document.querySelectorAll('.sidebar-section:first-child .module-list li');
            \\        moduleLinks.forEach(li => {
            \\            const link = li.querySelector('a');
            \\            if (!link) return;
            \\            const text = link.textContent.toLowerCase();
            \\            li.style.display = text.includes(query) ? 'block' : 'none';
            \\        });
            \\
            \\        // Search in page content (functions, classes)
            \\        const items = document.querySelectorAll('.item-row');
            \\        items.forEach(item => {
            \\            const signature = item.querySelector('.signature');
            \\            const desc = item.querySelector('.item-desc');
            \\            const sigText = signature ? signature.textContent.toLowerCase() : '';
            \\            const descText = desc ? desc.textContent.toLowerCase() : '';
            \\
            \\            if (sigText.includes(query) || descText.includes(query)) {
            \\                item.style.display = '';
            \\            } else {
            \\                item.style.display = 'none';
            \\            }
            \\        });
            \\
            \\        // If query is empty, show all
            \\        if (query === '') {
            \\            moduleLinks.forEach(li => li.style.display = 'block');
            \\            items.forEach(item => item.style.display = '');
            \\        }
            \\    });
            \\
            \\    // Focus search with '/' key
            \\    document.addEventListener('keydown', function(e) {
            \\        if (e.key === '/' && document.activeElement !== searchInput) {
            \\            e.preventDefault();
            \\            searchInput.focus();
            \\        }
            \\    });
            \\});
            \\
        );
    }

    fn getModuleFileName(self: *DocGenerator, module_name: []const u8) ![]const u8 {
        // Convert src/foo.mufi -> foo.html
        var name = module_name;

        // Remove .mufi extension if present
        if (std.mem.endsWith(u8, name, ".mufi")) {
            name = name[0 .. name.len - 5];
        }

        // Remove src/ prefix if present
        if (std.mem.startsWith(u8, name, "src/")) {
            name = name[4..];
        }

        // Replace / with _ for nested modules
        var result = try self.allocator.alloc(u8, name.len + 5); // +5 for ".html"
        var i: usize = 0;
        for (name) |c| {
            result[i] = if (c == '/' or c == '\\') '_' else c;
            i += 1;
        }

        // Add .html extension
        @memcpy(result[i .. i + 5], ".html");

        return result;
    }
};

/// Generate documentation for a MufiZ project
pub fn generateDocs(allocator: std.mem.Allocator, project_name: []const u8, compiler_version: []const u8, wasm_path: ?[]const u8) !void {
    std.debug.print("📚 Generating documentation for '{s}'...\n", .{project_name});

    var doc_gen = try DocGenerator.init(allocator, project_name, "docs");
    defer doc_gen.deinit();

    // Scan src directory for .mufi files
    doc_gen.scanDirectory("src") catch |err| {
        if (err == error.FileNotFound) {
            std.debug.print("❌ Error: src/ directory not found\n", .{});
        }
        return err;
    };

    // Generate documentation
    try doc_gen.generate(compiler_version, wasm_path);
    std.debug.print("✅ Documentation generated at: {s}/index.html\n", .{doc_gen.output_dir});

    std.debug.print("\n💡 To view the documentation:\n", .{});
    std.debug.print("   Open docs/index.html in your browser\n", .{});
    std.debug.print("   Or run: python3 -m http.server -d docs\n", .{});
}
