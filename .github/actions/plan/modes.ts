export type Mode = {
  name: string;
  // What the mode runs, from the root of the repository.
  run: string;
  // Set on a mode that runs tests, so that what they leave is kept when they fail.
  keepsTestResults?: true;
  platformIndependent?: true;
};

export type Modes = Record<string, Mode>;

export const code = {
  testPackage: {
    name: "test the package",
    run: "./Scripts/test-package",
  },
  testApp: {
    name: "test the app",
    run: "./Scripts/test-app",
    keepsTestResults: true,
  },
  // One mode for all of these: every mode takes a runner, GitHub has few with this Xcode, and a
  // job that gets none in a quarter of an hour is cancelled.
  check: {
    name: "check",
    run: "./Scripts/check",
  },
} satisfies Modes;

export const build = {
  build: {
    name: "build for release",
    run: "./Scripts/build-app",
  },
} satisfies Modes;
