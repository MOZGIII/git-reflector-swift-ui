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
  build: {
    name: "build for release",
    run: "./Scripts/build-app",
  },
  format: {
    name: "format",
    run: "./Scripts/format --check",
  },
  strings: {
    name: "string catalogs",
    run: "./Scripts/sync-strings --check",
  },
} satisfies Modes;

export const build = {
  build: {
    name: "build for release",
    run: "./Scripts/build-app",
  },
} satisfies Modes;
