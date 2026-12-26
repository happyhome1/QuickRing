// All screenshots are made from a disposable workspace via the offline test bridge.
const fs = require("node:fs")
const withPage = require("./bridge.cjs")
process.env.QUICKRING_SHOTS ||= "output/preview"
fs.mkdirSync(process.env.QUICKRING_SHOTS, { recursive: true })

withPage(async ({ page, shot }) => {
  const preview = async name => {
    await page.mouse.move(10, 10)
    await page.locator("#notice").waitFor({ state: "hidden" })
    await page.waitForFunction(() => !document.querySelector("[aria-busy=true]"))
    await shot(name)
  }
  await page.getByText("试用示例").click()
  await page.waitForFunction(() => document.querySelectorAll(".task-row").length === 5)
  await preview("overview")
  await page.locator(".symbol").nth(3).click()
  await page
    .getByLabel("收录正文", { exact: true })
    .fill("试试用车窗里的倒影开场，等列车驶过，再露出站台上的人。")
  await page.getByRole("button", { name: "补充标签", exact: true }).click()
  await page.getByLabel("收录标签", { exact: true }).fill("#开场 #分镜")
  await preview("quick-capture")
  await page.locator(".symbol").nth(4).click()
  await page.locator(".skill-row").first().waitFor()
  await page.locator(".theme").click()
  await page.waitForFunction(() => document.querySelector("#dial-preview").dataset.skin === "night")
  await preview("skills")
}).catch(e => {
  console.error(e)
  process.exitCode = 1
})
