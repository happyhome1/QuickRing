// Check packaged bytes, including the Mach-O symbol tables which plain strings can miss.
const fs = require("node:fs")
const path = require("node:path")
const crypto = require("node:crypto")
const assert = require("node:assert/strict")

const bundle = process.argv[2]
assert(bundle && path.basename(bundle) === "QuickRing.app", "Pass a packaged QuickRing.app")
const service = "XPCServices/local.quickring.desktop.Feishu.xpc/Contents"
const expected = new Map([
  ["Info.plist", null],
  ["MacOS/QuickRing", null],
  ["_CodeSignature/CodeResources", null],
  ["Resources/QuickRing.icns", null],
  ...["index.html", "app.js", "motion.js", "panel.css", "ring.css"].map(name => [
    "Resources/UI/" + name,
    null,
  ]),
  ...["Info.plist", "MacOS/QuickRingFeishu", "_CodeSignature/CodeResources"].map(name => [
    service + "/" + name,
    null,
  ]),
])
const skills = fs.readFileSync("Tests/resources.sha256", "utf8").trim().split("\n")
assert.equal(skills.length, 12, "Expected twelve built-in prompts")
for (const line of skills) {
  const [, sha, name] = line.match(/^([0-9a-f]{64})  Assets\/Skills\/([^/]+\.md)$/) || []
  assert(name, "Invalid prompt manifest")
  expected.set("Resources/Skills/" + name.normalize("NFC"), sha)
}
const allowed = new Map([...expected].map(([file, hash]) => ["Contents/" + file, hash]))
const dirNames = new Set()
for (const key of allowed.keys()) {
  let parent = path.posix.dirname(key)
  while (parent !== ".") {
    dirNames.add(parent)
    parent = path.posix.dirname(parent)
  }
}
const markers = [
  "/Users/",
  "/private/var/folders/",
  "/var/folders/",
  "/Volumes/",
  process.cwd(),
  fs.realpathSync(process.cwd()),
].filter(p => p.length > 3)
const secrets =
  /(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|(?:cli|ou)_[a-z0-9]{14,}|(?:xox[bapr]-|sk-proj-)[A-Za-z0-9_-]{20,})/i
function visit(dir, relative = "") {
  for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
    const key = relative + item.name.normalize("NFC")
    const location = path.join(dir, item.name)
    if (item.isDirectory()) {
      assert(dirNames.has(key), "Unexpected package directory: " + key)
      visit(location, key + "/")
      continue
    }
    assert(item.isFile() && allowed.has(key), "Unapproved package entry: " + key)
    const raw = fs.readFileSync(location)
    if (allowed.get(key)) {
      assert.equal(
        crypto.createHash("sha256").update(raw).digest("hex"),
        allowed.get(key),
        "Changed built-in prompt: " + key
      )
    }
    for (const text of markers) {
      assert(
        !raw.includes(text) && !raw.includes(Buffer.from(text, "utf16le")),
        "Found a local path in " + key
      )
    }
    assert(!secrets.test(raw.toString("latin1")), "Credential pattern in " + key)
    allowed.delete(key)
  }
}
assert(fs.lstatSync(bundle).isDirectory(), "Invalid bundle")
visit(bundle)
assert.equal(allowed.size, 0, "Missing package entries: " + [...allowed.keys()].join(", "))
console.log("Checked " + expected.size + " package files, including the app and the XPC executable.")
