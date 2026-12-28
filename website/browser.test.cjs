const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium, webkit } = require("playwright");

const origin = "https://spokn.nheer.io";
const live = process.argv.includes("--live");
const policy = fs.readFileSync(path.join(__dirname, "public/_headers"), "utf8")
  .match(/Content-Security-Policy: (.*)/)[1];
const errors = [];

async function open(browser, options, mode) {
  const page = await browser.newPage({ reducedMotion: "reduce", ...options });
  page.setDefaultTimeout(5000);
  page.on("pageerror", (e) => errors.push(e.message));
  page.on("request", (r) => {
    const url = new URL(r.url());
    if (url.origin !== origin || url.pathname.startsWith("/_events/")) errors.push(url.pathname);
  });
  if (live) {
    await page.route("**/_events/**", route => route.abort());
  } else {
    // All non-static requests are errors, including any real counter calls.
    await page.route("**/*", async (route) => {
      const url = new URL(route.request().url());
      if (url.protocol === "blob:") return route.continue();
      if (url.origin !== origin || url.pathname.startsWith("/_events/")) return route.abort();
      const file = path.join(__dirname, "dist", url.pathname.replace(/\/$/, "/index.html"));
      // Media engines request byte ranges, including a two-byte probe in WebKit.
      if (url.pathname.endsWith(".m4a")) {
        const { default: worker } = await import("./worker.mjs");
        const request = new Request(url, { headers: route.request().headers() });
        const response = await worker.fetch(request, {
          ASSETS: { fetch: async () => new Response(fs.readFileSync(file), {
            headers: { "Content-Type": "audio/mp4" },
          }) },
        });
        return route.fulfill({
          status: response.status, headers: Object.fromEntries(response.headers),
          body: Buffer.from(await response.arrayBuffer()),
        });
      }
      return route.fulfill({ path: file, headers: { "content-security-policy": policy } });
    });
  }
  if (mode) await page.addInitScript((mode) => {
    Object.defineProperties(navigator, {
      webdriver: { value: mode === "automated" },
      doNotTrack: { value: mode === "dnt" ? "1" : "0" },
      globalPrivacyControl: { value: mode === "gpc" },
    });
    if (mode === "hidden") Object.defineProperty(document, "visibilityState", { value: "hidden", configurable: true });
    window.sent = [];
    window.fetch = (url, init) => {
      window.sent.push([url, init]);
      return Promise.reject(Error("Offline"));
    };
    document.addEventListener("click", (e) => { if (e.target.closest("a")) e.preventDefault(); });
  }, mode);
  const response = await page.goto(origin + "/#demo");
  assert.equal(response.status(), 200);
  assert.equal(response.headers()["content-security-policy"], policy);
  if (live) {
    assert.equal(response.headers()["referrer-policy"], "no-referrer");
    assert.equal(response.headers()["x-frame-options"], undefined);
    assert.equal(response.headers()["set-cookie"], undefined);
  }
  await page.waitForSelector("#play:visible");
  return page;
}

async function accessibility(page) {
  await page.evaluate(fs.readFileSync(require.resolve("axe-core/axe.min.js"), "utf8"));
  const issues = await page.evaluate(async () =>
    (await window.axe.run()).violations.map((v) => [v.id, v.nodes.map((n) => n.target)]));
  assert.deepEqual(issues, []);
}

const activeWord = "#passage button[aria-current]";
const word = (page, name) => page.locator("#passage").getByRole("button", { name, exact: true });

async function desktop(browser) {
  const page = await open(browser, { viewport: { width: 1440, height: 980 } });
  assert.equal(await page.locator("link[rel=canonical]").getAttribute("href"), origin + "/");
  for (const href of ["https://nheer.io/?v=1", "https://github.com/niklas-heer/spokn-tts",
    "https://github.com/niklas-heer/spokn-tts/blob/main/docs/embedded-voices.md",
    "https://github.com/niklas-heer/spokn-tts/releases/latest"]) {
    assert.ok(await page.locator('a[href="' + href + '"]').count(), href);
  }
  await page.waitForFunction(() => Math.abs(document.querySelector("audio").duration - 14.6) < .1);
  assert.equal(await page.locator("#passage button").count(), 38);
  assert.equal(await page.textContent(activeWord), "This");
  await accessibility(page);
  await page.keyboard.press("Space");
  await page.waitForFunction(() => document.querySelector("audio").currentTime >= .6);
  await page.keyboard.press("Space");
  assert.ok(await page.evaluate(() => document.querySelector("audio").paused));
  assert.equal(await page.textContent(activeWord), "quiet");
  await page.keyboard.press("ArrowRight");
  assert.equal(await page.textContent(activeWord), "The");
  await page.keyboard.press("ArrowLeft");
  assert.equal(await page.textContent(activeWord), "This");
  await page.focus(activeWord);
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("Enter");
  assert.equal(await page.textContent(activeWord), "is");
  assert.ok(await page.evaluate(() => document.querySelector("audio").paused));
  await word(page, "Select").click();
  assert.equal(await page.textContent(activeWord), "Select");
  assert.equal(await page.evaluate(() => document.querySelector("audio").currentTime), 7.78);
  await page.click("#next");
  assert.equal(await page.textContent(activeWord), "Press");
  assert.equal(await page.isDisabled("#next"), true);
  await page.click("#prev");
  await page.focus("#speed");
  await page.keyboard.press("End");
  assert.equal(await page.textContent("#multiplier"), "2×");
  assert.equal(await page.evaluate(() => document.querySelector("audio").playbackRate), 2);
  await page.click("#play");
  await word(page, "Escape").click();
  await page.waitForFunction(() => document.querySelector("audio").ended);
  assert.equal(await page.textContent(activeWord), "dismiss.");
  assert.equal(await page.getAttribute("#play", "aria-label"), "Replay passage");
  await page.click("#play");
  await page.waitForFunction(() => {
    const a = document.querySelector("audio");
    return !a.paused && a.currentTime > 0 && a.currentTime < 2;
  });
  await page.click("#play");
  await page.emulateMedia({ colorScheme: "dark" });
  await accessibility(page);
  for (const width of [320, 360, 390, 430, 540, 541, 768, 791, 900, 941, 1024, 1440, 1920]) {
    await page.setViewportSize({ width, height: 900 });
    const overflow = await page.evaluate(() => Array.from(document.querySelectorAll(
      "body, header, .titlebar, .position, .passage, .controls, .buttons, .rate, .languages, .voice, .install, .command, footer",
    )).filter((el) => el.scrollWidth > el.clientWidth + 1).map((el) => el.className || el.nodeName));
    assert.deepEqual(overflow, [], width + " " + overflow);
    await header(page, width);
  }
  // One sample at a time, and never together with the passage.
  const pressed = () => page.locator('.voice[aria-pressed="true"] strong').allTextContents();
  await page.click("#play");
  await page.waitForSelector("#play.playing");
  await page.click('.voice:has-text("Mara")');
  await page.waitForSelector('.voice.playing:has-text("Mara")');
  assert.ok(await page.evaluate(() => document.querySelector("audio").paused));
  await page.click('.voice:has-text("Owen")');
  await page.waitForSelector('.voice.playing:has-text("Owen")');
  assert.deepEqual(await pressed(), ["Owen"]);
  assert.equal(await page.textContent("#sample"), "Owen is reading.");
  await page.click("#play");
  await page.waitForSelector("#play.playing");
  await page.waitForFunction(() => !document.querySelector(".voice.playing"));
  assert.deepEqual(await pressed(), []);
  await page.click("#play");
  if (live) {
    assert.equal((await page.request.get(origin + "/unknown-page/")).status(), 404);
    const res = await page.request.post(origin + "/_events/view", {
      headers: { Origin: origin, "Sec-Fetch-Site": "same-origin", "X-Site-Event": "1", DNT: "1" },
    });
    assert.equal(res.status(), 204);
  }
  assert.deepEqual(await page.context().cookies(), []);
  await page.close();
}

// Every link stays on one line, inside the header.
async function header(page, width) {
  const crowded = await page.evaluate(() => {
    const box = document.querySelector("header");
    return box.scrollWidth > box.clientWidth + 1 || Array.from(document.querySelectorAll("nav a"))
      .some((a) => a.getBoundingClientRect().height > 48);
  });
  assert.equal(crowded, false, "header " + width);
}

async function changelog(browser) {
  const page = await browser.newPage({ viewport: { width: 1280, height: 900 } });
  if (!live) await page.route("**/*", (route) => {
    const name = new URL(route.request().url()).pathname.replace(/\/$/, "/index.html");
    return route.fulfill({ path: path.join(__dirname, "dist", name), headers: { "content-security-policy": policy } });
  });
  assert.equal((await page.goto(origin + "/changelog/")).status(), 200);
  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme });
    await accessibility(page);
  }
  for (const width of [320, 390, 540, 768, 1280]) {
    await page.setViewportSize({ width, height: 900 });
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "changelog " + width);
    await header(page, width);
  }
  await page.close();
}

async function touch(browser) {
  const page = await open(browser, { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  await word(page, "Select").tap();
  await page.waitForFunction(() => {
    const a = document.querySelector("audio");
    return !a.paused && a.currentTime > 8.5;
  });
  await page.tap("#play");
  assert.ok(await page.evaluate(() => document.querySelector("audio").paused));
  await word(page, "words").tap();
  assert.equal(await page.textContent(activeWord), "words");
  assert.ok(await page.evaluate(() => document.querySelector("audio").paused));
  await page.tap("#prev");
  assert.equal(await page.textContent(activeWord), "This");
  const slider = await page.locator("#speed").boundingBox();
  await page.touchscreen.tap(slider.x + slider.width - 6, slider.y + slider.height / 2);
  assert.equal(await page.textContent("#multiplier"), "2×");
  await page.tap("#play");
  await page.waitForFunction(() => document.querySelector("audio").currentTime > .45);
  assert.notEqual(await page.textContent(activeWord), "This");
  await page.close();
}

async function samples(browser) {
  const page = await open(browser, { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  assert.equal(await page.locator(".voice").count(), 8);
  for (const name of await page.locator(".voice strong").allTextContents()) {
    await page.tap(`.voice:has-text("${name}")`);
    await page.waitForSelector(`.voice.playing:has-text("${name}")`);
  }
  await page.close();
}

async function privacy(browser) {
  for (const mode of ["normal", "automated", "dnt", "gpc", "hidden"]) {
    const page = await open(browser, {}, mode);
    if (mode === "hidden") {
      assert.deepEqual(await page.evaluate(() => window.sent), []);
      await page.evaluate(() => {
        delete document.visibilityState;
        document.dispatchEvent(new Event("visibilitychange"));
      });
    }
    await page.evaluate(() => Object.defineProperty(navigator, "clipboard",
      { value: { writeText: async (value) => { window.copiedCommand = value; } } }));
    for (const key of ["Home", "End"]) {
      await page.click("#play");
      await page.waitForSelector("#play.playing");
      await page.click("#play");
      await page.click("#next");
      await page.focus("#speed");
      await page.keyboard.press(key);
    }
    await page.click("#copy");
    assert.equal(await page.evaluate(() => window.copiedCommand), "brew install --cask niklas-heer/tap/spokn");
    await page.evaluate(() => { navigator.clipboard.writeText = async () => { throw Error("blocked"); }; });
    await page.click("#copy");
    assert.equal(await page.evaluate(() => getSelection().toString()), await page.textContent("code"));
    await page.click("[data-event=install]");
    await page.click("[data-event=docs]");
    await page.click("[data-event=github]");
    const expected = ["normal", "hidden"].includes(mode)
      ? ["view", "play", "seek", "speed", "install", "docs", "github"] : [];
    assert.deepEqual(await page.evaluate(() => window.sent), expected.map((name) => ["/_events/" + name, {
      method: "POST", headers: { "X-Site-Event": "1" }, keepalive: true,
      credentials: "omit", referrerPolicy: "no-referrer", redirect: "error",
    }]));
    await page.close();
  }
}

(async () => {
  for (const engine of [chromium, webkit]) {
    const browser = await engine.launch();
    try {
      if (engine === chromium) {
        await desktop(browser);
        await changelog(browser);
        if (!live) await privacy(browser);
      }
      await touch(browser);
      await samples(browser);
    } finally { await browser.close(); }
    assert.deepEqual(errors, []);
    console.log(engine.name(), live ? "live" : "local", "passed");
  }
})().catch((e) => { console.error(e); process.exitCode = 1; });
