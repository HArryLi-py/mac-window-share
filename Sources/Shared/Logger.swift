import os.log

public enum Logger {
    public static let shared = os.Logger(subsystem: "com.macwindowshare", category: "app")
}
