#!/usr/bin/env node
'use strict';

// Resolve checked-in binaries for local builds and CI without private access.
const fs = require('node:fs');
const path = require('node:path');

const targets = {
  'android-arm64': 'so',
  'android-armv7': 'so',
  'windows-x64': 'dll',
  'linux-x86_64': 'so',
  'macos-arm64': 'dylib',
  'macos-x86_64': 'dylib',
  'ios-arm64': 'a',
  'ios-sim-arm64': 'a',
  'ios-sim-x86_64': 'a',
};

function parseArgs(argv) {
  const options = { stageAndroid: false, hostLibrary: false };
  for (const arg of argv) {
    if (arg === '--stage-android') options.stageAndroid = true;
    else if (arg === '--host-library') options.hostLibrary = true;
    else throw new Error(`unknown option: ${arg}`);
  }
  if (options.stageAndroid && options.hostLibrary) {
    throw new Error('--stage-android and --host-library cannot be combined');
  }
  return options;
}

function resolveCore(root) {
  const pubspec = fs.readFileSync(path.join(root, 'pubspec.yaml'), 'utf8');
  const appVersion = /^version:\s*(\S+)\s*$/m.exec(pubspec)?.[1];
  if (!appVersion) throw new Error('missing App version in pubspec.yaml');
  return {
    directory: path.join(root, 'prebuilt', 'core'),
    appVersion,
    artifacts: Object.entries(targets).map(([platform, extension]) => ({
      platform,
      file: `fqapi_core-${appVersion}-${platform}.${extension}`,
    })),
  };
}

function stageAndroid(root, core) {
  for (const [platform, abi] of [
    ['android-arm64', 'arm64-v8a'],
    ['android-armv7', 'armeabi-v7a'],
  ]) {
    const artifact = core.artifacts.find((item) => item.platform === platform);
    const directory = path.join(root, 'android/app/src/main/jniLibs', abi);
    fs.mkdirSync(directory, { recursive: true });
    fs.copyFileSync(
      path.join(core.directory, artifact.file),
      path.join(directory, 'libfqapi_core.so'),
    );
  }
}

function hostLibrary(core, platform = process.platform, arch = process.arch) {
  const name = {
    win32: { x64: 'windows-x64' },
    linux: { x64: 'linux-x86_64' },
    darwin: { arm64: 'macos-arm64', x64: 'macos-x86_64' },
  }[platform]?.[arch];
  if (!name) throw new Error(`no checked-in core for ${platform}/${arch}`);
  return path.join(
    core.directory,
    core.artifacts.find((item) => item.platform === name).file,
  );
}

function main(argv) {
  const options = parseArgs(argv);
  const root = path.resolve(__dirname, '..');
  const core = resolveCore(root);
  if (options.stageAndroid) stageAndroid(root, core);
  if (options.hostLibrary) process.stdout.write(`${hostLibrary(core)}\n`);
  else
    console.log(
      JSON.stringify(
        { ...core, staged_android: options.stageAndroid },
        null,
        2,
      ),
    );
}

if (require.main === module) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(`core preparation failed: ${error.message}`);
    process.exitCode = 1;
  }
}
module.exports = { parseArgs, resolveCore, stageAndroid, hostLibrary };
