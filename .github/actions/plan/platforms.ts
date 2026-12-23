export type RunnerOS = "xcode-27";

export type Platform = {
  name: string;
  os: RunnerOS;
  // The Xcode to build with, as a path on the runner.
  xcode: string;
  essential: boolean;
  env: Record<string, string>;
  artifactMarker: string;
  isBroken: boolean;
};

export type Platforms = Record<string, Platform>;

// All the platforms that we support, and their respective settings.
export const all = {
  macos27_aarch64: {
    name: "macOS 27 (aarch64)",
    // The app needs macOS 27, and this is the image that has it, with Xcode 27.
    os: "xcode-27",
    xcode: "/Applications/Xcode_27.3.app",
    essential: true,
    env: {},
    artifactMarker: "aarch64",
    isBroken: false,
  },
} satisfies Platforms;

// A platform for running things that are platform-independent. Everything here needs Xcode,
// so there is no cheaper one to run them on.
export const core = all.macos27_aarch64 satisfies Platform;
