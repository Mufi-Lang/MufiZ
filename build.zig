const std = @import("std");

const release_targets: []const std.Target.Query = &.{
    .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu },
    .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .aarch64, .os_tag = .linux },
    .{ .cpu_arch = .arm, .os_tag = .linux, .abi = .gnueabihf },
    .{ .cpu_arch = .arm, .os_tag = .linux, .abi = .musleabihf },
    .{ .cpu_arch = .arm, .os_tag = .linux, .abi = .gnueabi },
    .{ .cpu_arch = .arm, .os_tag = .linux, .abi = .musleabi },
    .{ .cpu_arch = .aarch64, .os_tag = .macos },
    .{ .cpu_arch = .aarch64, .os_tag = .windows },
    .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu },
    .{ .cpu_arch = .mips64, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .mips64el, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .mipsel, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .mips, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .powerpc64, .os_tag = .linux, .abi = .gnu },
    .{ .cpu_arch = .powerpc64, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .powerpc64, .os_tag = .linux },
    .{ .cpu_arch = .powerpc, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .powerpc, .os_tag = .linux },
    .{ .cpu_arch = .powerpc64le, .os_tag = .linux, .abi = .gnu },
    .{ .cpu_arch = .powerpc64le, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .powerpc64le, .os_tag = .linux },
    .{ .cpu_arch = .riscv64, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .riscv64, .os_tag = .linux },
    .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu },
    .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .x86_64, .os_tag = .linux },
    .{ .cpu_arch = .x86, .os_tag = .linux, .abi = .gnu },
    .{ .cpu_arch = .x86, .os_tag = .linux, .abi = .musl },
    .{ .cpu_arch = .x86, .os_tag = .linux },
    .{ .cpu_arch = .x86, .os_tag = .windows, .abi = .gnu },
    .{ .cpu_arch = .x86_64, .os_tag = .macos },
    .{ .cpu_arch = .x86_64, .os_tag = .windows },
    .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    .{ .cpu_arch = .loongarch64, .os_tag = .linux },
};

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const multi = b.option(bool, "multi", "Build executables for all release targets") orelse false;
    const features = createFeatureOptions(b);
    const debug = createDebugOptions(b);

    const lib = b.addLibrary(.{
        .name = "mufiz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/lib.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    configureModule(lib.root_module, features, debug);
    b.installArtifact(lib);

    const exe = createExecutable(b, target, optimize, features, debug);
    b.installArtifact(exe);
    b.step("check", "Check if MufiZ compiles").dependOn(&exe.step);
    setupRunStep(b, exe);
    setupTests(b, target, optimize, features, debug);
    setupDocs(b, features, debug);

    const wasi_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .wasi,
    });
    const wasm = createExecutable(b, wasi_target, optimize, features, debug);
    const install_wasm = b.addInstallArtifact(wasm, .{
        .dest_dir = .{ .override = .{ .custom = "wasm" } },
    });
    const repl = b.addExecutable(.{
        .name = "repl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasm_repl.zig"),
            .target = wasi_target,
            .optimize = optimize,
        }),
    });
    configureModule(repl.root_module, features, debug);
    repl.entry = .disabled;
    repl.rdynamic = true;
    const install_repl = b.addInstallArtifact(repl, .{
        .dest_dir = .{ .override = .{ .custom = "wasm" } },
    });
    const wasm_step = b.step("wasm", "Build the WASI interpreter and REPL");
    wasm_step.dependOn(&install_wasm.step);
    wasm_step.dependOn(&install_repl.step);

    if (multi) {
        for (release_targets) |query| {
            const release_exe = createExecutable(b, b.resolveTargetQuery(query), optimize, features, debug);
            const install = b.addInstallArtifact(release_exe, .{
                .dest_dir = .{ .override = .{ .custom = try query.zigTriple(b.allocator) } },
            });
            b.getInstallStep().dependOn(&install.step);
        }
    }
}

fn setupDocs(b: *std.Build, features: *std.Build.Step.Options, debug: *std.Build.Step.Options) void {
    const generator = b.addExecutable(.{
        .name = "mufiz-stdlib-docs",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/stdlib_docs.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
    configureModule(generator.root_module, features, debug);

    const run = b.addRunArtifact(generator);
    const output = run.addOutputDirectoryArg2("mufi-stdlib-docs", .{});
    const install = b.addInstallDirectory(.{
        .source_dir = output,
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate the Mufi standard-library reference").dependOn(&install.step);
}

fn createFeatureOptions(b: *std.Build) *std.Build.Step.Options {
    const options = b.addOptions();
    const VmBackend = enum { stack, register };
    const backend = b.option(VmBackend, "default-vm", "Default execution backend") orelse .stack;
    options.addOption(bool, "register_vm_default", backend == .register);
    options.addOption(bool, "enable_net", b.option(bool, "enable_net", "Enable native HTTP requests") orelse true);
    options.addOption(bool, "enable_fs", b.option(bool, "enable_fs", "Enable File System features") orelse true);
    options.addOption(bool, "sandbox", b.option(bool, "sandbox", "Enable Sandbox Mode (REPL only)") orelse false);
    options.addOption(bool, "constant_folding", b.option(bool, "constant-folding", "Fold constant expressions during bytecode emission") orelse true);
    return options;
}

fn createDebugOptions(b: *std.Build) *std.Build.Step.Options {
    const options = b.addOptions();
    options.addOption(bool, "print_code", b.option(bool, "print_code", "Enables printing the OpCodes for Debugging") orelse false);
    options.addOption(bool, "trace_exec", b.option(bool, "trace_exec", "Enables Tracing for Debugging") orelse false);
    options.addOption(bool, "stress_gc", b.option(bool, "stress_gc", "Enables GC Stressing") orelse false);
    options.addOption(bool, "log_gc", b.option(bool, "log_gc", "Enables Logging the GC allocations") orelse false);
    return options;
}

fn configureModule(
    module: *std.Build.Module,
    features: *std.Build.Step.Options,
    debug: *std.Build.Step.Options,
) void {
    module.addOptions("features", features);
    module.addOptions("debug", debug);
}

fn createExecutable(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    features: *std.Build.Step.Options,
    debug: *std.Build.Step.Options,
) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = "mufiz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    configureModule(exe.root_module, features, debug);
    return exe;
}

fn setupRunStep(b: *std.Build, exe: *std.Build.Step.Compile) void {
    const run_cmd = if (exe.root_module.resolved_target.?.result.os.tag == .wasi) wasi: {
        const command = b.addSystemCommand(&.{ "wasmtime", "run", "--dir", "." });
        command.addArtifactArg(exe);
        break :wasi command;
    } else b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (@hasField(std.Build, "args")) {
        if (b.args) |args| run_cmd.addArgs(args);
    } else {
        if (b.option([]const []const u8, "args", "Arguments to pass to MufiZ")) |args| {
            run_cmd.addArgs(args);
        }
    }
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}

fn setupTests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    features: *std.Build.Step.Options,
    debug: *std.Build.Step.Options,
) void {
    const lib_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/lib.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    configureModule(lib_tests.root_module, features, debug);

    const run_lib_tests = b.addRunArtifact(lib_tests);
    const test_step = b.step("test", "Run library tests");
    test_step.dependOn(&run_lib_tests.step);
}
