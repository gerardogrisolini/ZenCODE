import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension FeaturePersistentProcess {
    func closeCurrentProcess(failure: FeaturePersistentProcessError) async {
        let endedGeneration = pendingEndNotice
        let pending = pendingResponse
        pendingResponse = nil
        pending?.continuation.resume(throwing: failure)

        let stdoutReader = stdoutReader
        self.stdoutReader = nil
        let stderrReader = stderrReader
        self.stderrReader = nil
        stdoutReader?.cancel()
        stderrReader?.cancel()

        let currentProcess = process
        process = nil
        generation = nil
        let inputHandle = inputHandle
        self.inputHandle = nil
        let outputHandle = outputHandle
        self.outputHandle = nil
        let errorHandle = errorHandle
        self.errorHandle = nil

        currentProcess?.terminationHandler = nil
        if let currentProcess, currentProcess.isRunning {
            FeatureProcessTreeSupervisor.terminateImmediately(currentProcess)
        }
        FeatureProcessDescriptors.closeQuietly(inputHandle)

        // Join cancelled readers before closing their descriptors. This avoids
        // an old reader racing a recycled file-descriptor number owned by an
        // unrelated process or pipe.
        if let stdoutReader {
            _ = await stdoutReader.value
        }
        if let stderrReader {
            _ = await stderrReader.value
        }
        FeatureProcessDescriptors.closeQuietly(outputHandle)
        FeatureProcessDescriptors.closeQuietly(errorHandle)

        stdoutBuffer.removeAll(keepingCapacity: true)
        if let endedGeneration {
            deliverProcessEnded(generation: endedGeneration)
        }
    }
}
