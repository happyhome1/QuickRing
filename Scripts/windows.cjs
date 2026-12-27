// Cross-platform. Invoke with npm run build:windows or npm run test:windows.
const fs = require("node:fs")
const path = require("node:path")
const { createHash } = require("node:crypto")
const { spawnSync } = require("node:child_process")
const assert = require("node:assert/strict")
const root = path.resolve(__dirname, "..")
const mod = path.join(root, "Windows")
const action = process.argv[2]
process.chdir(root)
assert(["build", "test", "prepare", "interop"].includes(action))
function run(command, args, folder = root, extra = {}) {
  const proc = spawnSync(command, args, {
    stdio: "inherit",
    cwd: folder,
    env: { ...process.env, ...extra },
    windowsHide: true,
  })
  if (proc.error) throw proc.error
  if (proc.status !== 0) throw Error(command + " " + args.join(" ") + " failed")
}
const go = (args, env = {}) => run("go", args, mod, { GOWORK: "off", ...env })
function prepare() {
  const assets = path.join(mod, "assets")
  // Only generated folders are replaceable, never follow a junction.
  for (const dir of [assets, path.join(assets, "ui"), path.join(assets, "skills")]) {
    if (fs.existsSync(dir)) assert(fs.lstatSync(dir).isDirectory() && !fs.lstatSync(dir).isSymbolicLink())
  }
  const entries = fs
    .readFileSync("Tests/resources.sha256", "utf8")
    .trim()
    .split(/\r?\n/)
    .map(line => {
      const [, hash, file] = line.match(/^([0-9a-f]{64})  (Assets\/Skills\/[^/\\:]+\.md)$/) || []
      assert(file && fs.lstatSync(file).isFile())
      assert.equal(createHash("sha256").update(fs.readFileSync(file)).digest("hex"), hash, file)
      return file
    })
  assert.equal(new Set(entries).size, 12)
  run(process.execPath, ["node_modules/typescript/bin/tsc", "-p", "RingUI"])
  const ui = ["index.html", "ring.css", "panel.css", "motion.js", "app.js"]
  for (const file of ui) {
    if (file !== "app.js") fs.copyFileSync("RingUI/" + file, ".build/ui/" + file)
  }
  for (const [dir, files] of [
    ["skills", entries],
    ["ui", ui.map(file => ".build/ui/" + file)],
  ]) {
    const out = path.join(assets, dir)
    fs.mkdirSync(out, { recursive: true })
    const expected = files.map(f => path.basename(f))
    for (const f of fs.readdirSync(out)) {
      assert(expected.includes(f), "Unexpected generated resource " + f)
      assert(fs.lstatSync(path.join(out, f)).isFile())
      fs.unlinkSync(path.join(out, f))
    }
    for (const f of files) fs.copyFileSync(f, path.join(out, path.basename(f)), fs.constants.COPYFILE_EXCL)
  }
  console.log("Prepared 5 local UI resources and 12 verified prompts.")
}
const windows = process.platform === "win32"
const target = arch => ({ GOOS: "windows", GOARCH: arch, CGO_ENABLED: "0" })
prepare()
if (action === "interop") {
  assert.equal(process.platform, "darwin", "Interop needs Swift and the macOS SDK.")
  go(["test", "-c", "-o", "../.build/QuickRingWindowsChecks", "."])
  run("swift", ["build", "-j", "4", "--product", "QuickRingChecks"])
  run(process.execPath, ["Tests/interop.cjs"])
}
if (action === "test") {
  go(["test", "-count=1", "./..."])
  go(["vet", "./..."])
  for (const arch of ["amd64", "arm64"]) go(["vet", "./..."], target(arch))
  const checks = path.join(root, ".build", "QuickRingWindowsChecks" + (windows ? ".exe" : ""))
  go(["test", "-c", "-o", checks, "."])
  for (const suite of ["ui", "connections", "tags", "nas", "windows", "motion"]) {
    run(process.execPath, ["Tests/" + suite + ".cjs", ...process.argv.slice(3)], root, {
      QUICKRING_WINDOWS_TEST: "1",
    })
  }
}
if (action === "build") {
  go(["run", "-mod=readonly", "./cmd/package", "resources"])
  go(["mod", "verify"])
  for (const arch of ["amd64", "arm64"]) {
    const dir = path.join(root, ".build", "windows", arch)
    fs.mkdirSync(dir, { recursive: true })
    const exe = path.join(dir, "QuickRing.exe")
    go(
      [
        "build",
        "-mod=readonly",
        "-trimpath",
        "-buildvcs=false",
        "-ldflags=-s -w -H=windowsgui -buildid=",
        "-o",
        exe,
        ".",
      ],
      target(arch)
    )
    if (windows && (process.arch === "x64" ? "amd64" : process.arch) === arch) run(exe, ["--self-test"])
  }
  go(["run", "-mod=readonly", "./cmd/package", "archive"])
}
