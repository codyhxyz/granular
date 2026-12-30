import PackagePlugin
import Foundation

/// Compiles every `Sources/granular/Kernels/*.metal` into a single
/// `granular.metallib`, then emits a generated Swift file that embeds that
/// metallib as a base64 string literal.
///
/// Why embed rather than load from a bundle: the embedded blob has no runtime
/// path or `Bundle.module` dependency, so `swift run`, a copied binary, and a
/// binary invoked from any working directory all behave identically. The
/// metallib is ALSO emitted as a plain file, which SwiftPM copies into
/// `granular_granular.bundle`, so a debugger/Metal capture can find it.
///
/// A `.metal` compile error propagates out of `/bin/sh` and fails `swift build`
/// with exit status 1. That is deliberate: the two kernel-implementation agents
/// need shader errors to be BUILD errors, not runtime surprises.
@main
struct GranularMetalPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let pkg = context.package.directoryURL
        let kernelsDir = pkg.appending(path: "Sources/granular/Kernels")
        let typesInclude = pkg.appending(path: "Sources/GranularShaderTypes/include")

        let fm = FileManager.default
        let metalFiles = ((try? fm.contentsOfDirectory(atPath: kernelsDir.path())) ?? [])
            .filter { $0.hasSuffix(".metal") }
            .sorted()                                 // stable order -> stable metallib
            .map { kernelsDir.appending(path: $0) }

        guard !metalFiles.isEmpty else {
            Diagnostics.error("No .metal files found in \(kernelsDir.path())")
            return []
        }

        // Headers are inputs too, so editing GranularCommon.h forces a rebuild.
        let headerFiles = ((try? fm.contentsOfDirectory(atPath: kernelsDir.path())) ?? [])
            .filter { $0.hasSuffix(".h") }
            .sorted()
            .map { kernelsDir.appending(path: $0) }
            + [typesInclude.appending(path: "GranularShaderTypes.h")]

        let work = context.pluginWorkDirectoryURL
        let libURL = work.appending(path: "granular.metallib")
        let swiftURL = work.appending(path: "GRMetallibBlob.swift")

        // Shared with the Xcode project, so both builds compile the kernels the same way.
        let script = pkg.appending(path: "Tools/embed-shaders.sh")

        return [
            .buildCommand(
                displayName: "Compiling Metal kernels (\(metalFiles.count) files)",
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: [script.path(), pkg.path(), work.path(), swiftURL.path()],
                inputFiles: metalFiles + headerFiles + [script],
                outputFiles: [libURL, swiftURL]
            )
        ]
    }
}
