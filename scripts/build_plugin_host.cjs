#!/usr/bin/env node
'use strict';

// Build and stage the open-source `fq_plugin_host` (wasmi) native library.
// Kept strictly separate from closed-source `prebuilt/core` (`fqapi_core`).
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const CRATE_DIR = path.join(ROOT, 'native', 'plugin_host');

function run(cmd, args, env = {}) {
  if (cmd === 'cargo') args = [args[0], '--locked', ...args.slice(1)];
  console.log(`> ${cmd} ${args.join(' ')}`);
  execFileSync(cmd, args, {
    cwd: CRATE_DIR,
    stdio: 'inherit',
    env: { ...process.env, ...env },
  });
}

function findNdkBin() {
  const candidates = [
    process.env.ANDROID_NDK_HOME,
    process.env.ANDROID_NDK_ROOT,
    process.env.ANDROID_NDK_LATEST_HOME,
  ].filter(Boolean);

  const sdk = process.env.ANDROID_HOME || process.env.ANDROID_SDK_ROOT;
  if (sdk && fs.existsSync(path.join(sdk, 'ndk'))) {
    const vers = fs.readdirSync(path.join(sdk, 'ndk')).sort().reverse();
    for (const v of vers) {
      candidates.push(path.join(sdk, 'ndk', v));
    }
  }

  const hostTag =
    process.platform === 'win32'
      ? 'windows-x86_64'
      : process.platform === 'darwin'
        ? 'darwin-x86_64'
        : 'linux-x86_64';

  for (const ndk of candidates) {
    const bin = path.join(
      ndk,
      'toolchains',
      'llvm',
      'prebuilt',
      hostTag,
      'bin',
    );
    if (fs.existsSync(bin)) return bin;
  }
  throw new Error(
    'Android NDK not found; set ANDROID_NDK_HOME or ANDROID_HOME',
  );
}

function buildAndroid(abis) {
  const ndkBin = findNdkBin();
  const ext = process.platform === 'win32' ? '.cmd' : '';
  const map = {
    'arm64-v8a': {
      target: 'aarch64-linux-android',
      linkerEnv: 'CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER',
      clang: `aarch64-linux-android24-clang${ext}`,
    },
    'armeabi-v7a': {
      target: 'armv7-linux-androideabi',
      linkerEnv: 'CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER',
      clang: `armv7a-linux-androideabi24-clang${ext}`,
    },
    x86_64: {
      target: 'x86_64-linux-android',
      linkerEnv: 'CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER',
      clang: `x86_64-linux-android24-clang${ext}`,
    },
  };

  for (const abi of abis) {
    const cfg = map[abi];
    if (!cfg) throw new Error(`Unsupported Android ABI: ${abi}`);
    const linker = path.join(ndkBin, cfg.clang);
    if (!fs.existsSync(linker)) {
      throw new Error(`NDK linker not found: ${linker}`);
    }
    run('cargo', ['build', '--release', '--lib', '--target', cfg.target], {
      [cfg.linkerEnv]: linker,
      RUSTFLAGS: [
        process.env.RUSTFLAGS,
        '-C link-arg=-Wl,-z,max-page-size=16384',
      ]
        .filter(Boolean)
        .join(' '),
    });
    const src = path.join(
      CRATE_DIR,
      'target',
      cfg.target,
      'release',
      'libfq_plugin_host.so',
    );
    const dstDir = path.join(
      ROOT,
      'android',
      'app',
      'src',
      'main',
      'jniLibs',
      abi,
    );
    fs.mkdirSync(dstDir, { recursive: true });
    const dst = path.join(dstDir, 'libfq_plugin_host.so');
    fs.copyFileSync(src, dst);
    console.log(`Staged ${dst} (${fs.statSync(dst).size} bytes)`);
  }
}

function buildWindows(outDir) {
  run('cargo', ['build', '--release', '--lib']);
  const src = path.join(CRATE_DIR, 'target', 'release', 'fq_plugin_host.dll');
  fs.mkdirSync(outDir, { recursive: true });
  const dst = path.join(outDir, 'fq_plugin_host.dll');
  fs.copyFileSync(src, dst);
  console.log(`Staged ${dst} (${fs.statSync(dst).size} bytes)`);
}

function buildLinux(outDir) {
  run('cargo', ['build', '--release', '--lib']);
  const src = path.join(CRATE_DIR, 'target', 'release', 'libfq_plugin_host.so');
  fs.mkdirSync(outDir, { recursive: true });
  const dst = path.join(outDir, 'libfq_plugin_host.so');
  fs.copyFileSync(src, dst);
  console.log(`Staged ${dst} (${fs.statSync(dst).size} bytes)`);
}

function buildMacos(outDir) {
  run('cargo', [
    'build',
    '--release',
    '--lib',
    '--target',
    'aarch64-apple-darwin',
  ]);
  run('cargo', [
    'build',
    '--release',
    '--lib',
    '--target',
    'x86_64-apple-darwin',
  ]);
  const arm = path.join(
    CRATE_DIR,
    'target',
    'aarch64-apple-darwin',
    'release',
    'libfq_plugin_host.dylib',
  );
  const x64 = path.join(
    CRATE_DIR,
    'target',
    'x86_64-apple-darwin',
    'release',
    'libfq_plugin_host.dylib',
  );
  fs.mkdirSync(outDir, { recursive: true });
  const dst = path.join(outDir, 'libfq_plugin_host.dylib');
  execFileSync('lipo', ['-create', arm, x64, '-output', dst], {
    stdio: 'inherit',
  });
  console.log(`Staged universal ${dst} (${fs.statSync(dst).size} bytes)`);
}

function buildIos(mode, outPath) {
  const sdk = mode === 'device' ? 'iphoneos' : 'iphonesimulator';
  const target =
    mode === 'device' ? 'aarch64-apple-ios' : 'aarch64-apple-ios-sim';
  const sdkRoot = execFileSync('xcrun', ['--sdk', sdk, '--show-sdk-path'], {
    encoding: 'utf8',
  }).trim();
  run('cargo', ['build', '--release', '--lib', '--target', target], {
    SDKROOT: sdkRoot,
  });
  const src = path.join(
    CRATE_DIR,
    'target',
    target,
    'release',
    'libfq_plugin_host.a',
  );
  const tmpDir = path.join(
    CRATE_DIR,
    'target',
    target,
    'release',
    'ios_repack',
  );
  fs.mkdirSync(tmpDir, { recursive: true });
  // Localize internal Rust std/compiler_builtins symbols via `ld -r` so
  // `-force_load` never collides with `libfqapi_core.a` in Runner.app.
  const exportList = path.join(tmpDir, 'exports.txt');
  fs.writeFileSync(
    exportList,
    [
      '_fq_plugin_free_string',
      '_fq_plugin_set_core_proxy',
      '_fq_plugin_inspect_zip',
      '_fq_plugin_load',
      '_fq_plugin_unload',
      '_fq_plugin_invoke',
      '_fq_plugin_get_logs',
    ].join('\n') + '\n',
  );
  const mergedObj = path.join(tmpDir, 'fq_plugin_host_merged.o');
  const platformFlag = mode === 'device' ? 'ios' : 'ios-simulator';
  execFileSync(
    'xcrun',
    [
      'ld',
      '-r',
      '-arch',
      'arm64',
      '-platform_version',
      platformFlag,
      '14.0',
      '14.0',
      '-all_load',
      '-exported_symbols_list',
      exportList,
      src,
      '-o',
      mergedObj,
    ],
    { stdio: 'inherit' },
  );
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  if (fs.existsSync(outPath)) fs.unlinkSync(outPath);
  execFileSync('xcrun', ['ar', 'rcs', outPath, mergedObj], {
    stdio: 'inherit',
  });
  console.log(
    `Staged localized ${outPath} (${fs.statSync(outPath).size} bytes)`,
  );
}

function main() {
  const args = process.argv.slice(2);
  if (args.includes('--android')) {
    const abisArg = args.find((a) => a.startsWith('--abis='));
    const abis = abisArg
      ? abisArg.slice('--abis='.length).split(',')
      : ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
    buildAndroid(abis);
  } else if (args.includes('--windows')) {
    const outArg = args.find((a) => a.startsWith('--out='));
    buildWindows(
      outArg
        ? outArg.slice('--out='.length)
        : path.join(ROOT, 'build', 'windows', 'x64', 'runner', 'Release'),
    );
  } else if (args.includes('--linux')) {
    const outArg = args.find((a) => a.startsWith('--out='));
    buildLinux(
      outArg
        ? outArg.slice('--out='.length)
        : path.join(ROOT, 'build', 'linux', 'x64', 'release', 'bundle', 'lib'),
    );
  } else if (args.includes('--macos')) {
    const outArg = args.find((a) => a.startsWith('--out='));
    buildMacos(
      outArg
        ? outArg.slice('--out='.length)
        : path.join(
            ROOT,
            'build',
            'macos',
            'Build',
            'Products',
            'Release',
            'fqapp.app',
            'Contents',
            'Frameworks',
          ),
    );
  } else if (args.includes('--ios-device')) {
    const outArg = args.find((a) => a.startsWith('--out='));
    buildIos(
      'device',
      outArg
        ? outArg.slice('--out='.length)
        : path.join(ROOT, 'build', 'ios', 'libfq_plugin_host.a'),
    );
  } else if (args.includes('--ios-simulator')) {
    const outArg = args.find((a) => a.startsWith('--out='));
    buildIos(
      'simulator',
      outArg
        ? outArg.slice('--out='.length)
        : path.join(ROOT, 'build', 'ios', 'libfq_plugin_host.a'),
    );
  } else {
    console.error(
      'Usage: node scripts/build_plugin_host.cjs --android|--windows|--linux|--macos|--ios-device|--ios-simulator [--out=...] [--abis=...]',
    );
    process.exit(2);
  }
}

main();
