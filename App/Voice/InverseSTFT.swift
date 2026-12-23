import Accelerate
import CoreML

/// The last step of the voice: an inverse short-time Fourier transform. It turns the spectrum of every frame back into
/// 1024 samples, and adds them up with those of its neighbours, which overlap. `sound` in `training/tts/vocoder.py`
/// does the same.
final class InverseSTFT {
    /// Samples from one frame to the next.
    static let hop = 256
    private let window = 1024, bins = 513
    private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!  // 2^10 = 1024
    private let hann = vDSP.window(
        ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)

    deinit { vDSP_destroy_fftsetup(fft) }

    /// - Parameter spectrum: [1, frames, 1026], for every frame the logarithms of the magnitudes of 513 frequencies, then
    ///   their phases.
    ///
    /// Everything is done with Accelerate, since plain loops would be slow in debug builds.
    func samples(_ spectrum: MLMultiArray, frames: Int) -> [Float] {
        let stride = spectrum.strides[1].intValue
        let count = (frames - 1) * Self.hop + window
        var out = [Float](repeating: 0, count: count)
        /// How much window every sample has got, to divide by in the end.
        var weight = out
        let hannSquared = vDSP.multiply(hann, hann)

        var row = [Float](repeating: 0, count: 2 * bins)
        var magnitudes = row
        var sines = row
        var cosines = row
        var real = row
        var imaginary = row
        var piece = [Float](repeating: 0, count: window)
        var n = Int32(bins)
        spectrum.withUnsafeBufferPointer(ofType: Float16.self) { p in
            for frame in 0..<frames {
                row.withUnsafeMutableBufferPointer { Self.convert(p.baseAddress! + frame * stride, to: $0) }
                vvexpf(&magnitudes, row, &n)
                vDSP.clip(magnitudes, to: 0...100, result: &magnitudes)
                row.withUnsafeBufferPointer { vvsincosf(&sines, &cosines, $0.baseAddress! + bins, &n) }
                vDSP.multiply(magnitudes, cosines, result: &real)
                vDSP.multiply(magnitudes, sines, result: &imaginary)
                imaginary[0] = real[bins - 1]  // where vDSP keeps the last frequency
                transform(&real, &imaginary, into: &piece)
                let start = frame * Self.hop
                out.withUnsafeMutableBufferPointer {
                    let to = $0.baseAddress! + start
                    vDSP_vma(piece, 1, hann, 1, to, 1, to, 1, vDSP_Length(window))
                }
                weight.withUnsafeMutableBufferPointer {
                    let to = $0.baseAddress! + start
                    vDSP_vadd(hannSquared, 1, to, 1, to, 1, vDSP_Length(window))
                }
            }
        }
        // Half a window at both ends is only there for the overlap.
        vDSP.clip(weight, to: 1e-8...1000, result: &weight)
        vDSP.divide(out, weight, result: &out)
        return Array(out[window / 2..<(count - window / 2)])
    }

    /// From the 16-bit numbers of the Neural Engine
    private static func convert(_ from: UnsafePointer<Float16>, to: UnsafeMutableBufferPointer<Float>) {
        let count = vImagePixelCount(to.count)
        var source = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: from), height: 1, width: count, rowBytes: 2 * to.count)
        var target = vImage_Buffer(data: to.baseAddress!, height: 1, width: count, rowBytes: 4 * to.count)
        vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
    }

    private func transform(_ real: inout [Float], _ imaginary: inout [Float], into piece: inout [Float]) {
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                piece.withUnsafeMutableBytes { piece in
                    var z = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    vDSP_fft_zrip(fft, &z, 1, 10, FFTDirection(FFT_INVERSE))
                    vDSP_ztoc(&z, 1, piece.bindMemory(to: DSPComplex.self).baseAddress!, 2, 512)
                }
            }
        }
        vDSP.multiply(1 / Float(window), piece, result: &piece)
    }
}
