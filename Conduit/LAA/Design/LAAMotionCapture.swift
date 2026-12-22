#if LAA_BUILD && DEBUG
/// Launch switches for motion captures (DEBUG only, read on the simulator by
/// `ConduitApp`; `LAAMotionPreviewUITests` passes them).
enum LAAMotionCapture {
    /// Shows every LAA control as under Reduce Motion: sets
    /// `laaForceReduceMotion` at the root, whatever the simulator's setting.
    static let forceReduceMotionArgument = "-LAA_FORCE_REDUCE_MOTION"
    /// Shows every LAA glass control as under Reduce Transparency (opaque
    /// `surface`): sets `laaForceReduceTransparency` at the root.
    static let forceReduceTransparencyArgument = "-LAA_FORCE_REDUCE_TRANSPARENCY"
}
#endif
