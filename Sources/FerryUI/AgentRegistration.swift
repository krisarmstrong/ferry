/// What macOS has of the agent's launchd registration.
public enum AgentRegistration: Sendable, Equatable {
  /// Registered and enabled, whether or not launchd manages to start it.
  case enabled
  /// Not registered. Ferry registers the agent at every launch, so only a failed `register()`
  /// leaves it so, or Remove Ferry.
  case notRegistered
  /// Turned off by the user, waiting for approval, or missing from the bundle.
  case off
}
