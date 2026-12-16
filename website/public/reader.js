const one = (selector) => document.querySelector(selector);
const sent = new Set();

function count(action) {
  if (location.origin !== "https://spokn.nheer.io" ||
      document.visibilityState !== "visible" || navigator.doNotTrack === "1" ||
      navigator.globalPrivacyControl || navigator.webdriver || sent.has(action)) return;
  sent.add(action);
  fetch("/_events/" + action, {
    method: "POST", headers: { "X-Site-Event": "1" }, keepalive: true,
    credentials: "omit", referrerPolicy: "no-referrer", redirect: "error",
  }).catch(() => {});
}

document.addEventListener("visibilitychange", () => count("view"));
count("view");
for (const link of document.querySelectorAll("[data-event]"))
  link.onclick = () => count(link.dataset.event);

// Parakeet word onsets in seconds, grouped by the original sentences.
const onsets = [
  [0, .32, .48, .64, 1.12, 1.36, 1.6],
  [2.08, 2.4, 2.72, 2.96, 3.28, 3.76, 4, 4.64, 4.88, 4.96, 5.36, 5.68, 6.08],
  [6.96, 7.44, 7.6, 8.24, 8.48, 8.8, 9.28, 9.92],
  [10.48, 10.8, 11.28, 11.52, 11.68, 12, 12.4, 12.72, 13.2, 13.36],
];
const times = onsets.flat();
const sentences = [...document.querySelectorAll(".passage span")];
const audio = one("#audio");
const statusLine = one("#status");
const play = one("#play");
const speed = one("#speed");
const words = [];
let current = -1;
let frame;
let started = false;

function focusWord(index) {
  words.forEach((word, i) => { word.tabIndex = i === index ? 0 : -1; });
  words[index].focus();
}

for (const [sentence, span] of sentences.entries()) {
  const tokens = span.textContent.split(" ");
  if (tokens.length !== onsets[sentence].length) throw Error("Transcript does not match the audio");
  span.replaceChildren();
  for (const [i, token] of tokens.entries()) {
    const button = document.createElement("button");
    const index = words.length;
    button.textContent = token;
    button.tabIndex = index ? -1 : 0;
    button.onclick = () => {
      seek(times[index]);
      if (!started || audio.ended) start();
    };
    button.onkeydown = (event) => {
      const offset = { ArrowLeft: -1, ArrowRight: 1 }[event.key];
      if (!offset) return;
      event.preventDefault();
      focusWord(Math.min(words.length - 1, Math.max(0, index + offset)));
    };
    if (i) span.append(" ");
    span.append(button);
    words.push(button);
  }
}

function render() {
  const now = audio.currentTime;
  const index = times.findLastIndex(time => time <= now + .001);
  if (current !== index) {
    if (current >= 0) {
      words[current].removeAttribute("aria-current");
      words[current].parentElement.classList.remove("reading");
    }
    words[index].setAttribute("aria-current", "true");
    words[index].parentElement.classList.add("reading");
    if (!one(".passage:focus-within"))
      words.forEach((word, i) => { word.tabIndex = i === index ? 0 : -1; });
    current = index;
    one("#next").disabled = sentences.at(-1).classList.contains("reading");
  }
  one("#elapsed").textContent = "0:" + String(Math.floor(now)).padStart(2, "0");
  if (audio.duration) one("#played rect").setAttribute("width", now / audio.duration * 672);
}

function tick() {
  render();
  if (!audio.paused) frame = requestAnimationFrame(tick);
}

function failed() {
  statusLine.textContent = "Couldn’t play the sample. Try the audio link below.";
}

function start() {
  if (audio.ended) audio.currentTime = 0;
  audio.play().catch(error => {
    if (error.name !== "AbortError") failed();
  });
}

function toggle() {
  if (audio.paused) start();
  else audio.pause();
}

function seek(time) {
  audio.currentTime = time;
  render();
  if (audio.paused) statusLine.textContent = "Press play to hear this word.";
  count("seek");
}

function jump(delta) {
  const index = sentences.findIndex(span => span.classList.contains("reading"));
  seek(onsets[Math.max(0, Math.min(index + delta, onsets.length - 1))][0]);
}

audio.onplaying = () => {
  started = true;
  play.classList.add("playing");
  play.setAttribute("aria-label", "Pause passage");
  statusLine.textContent = "Choose a word to jump there.";
  count("play");
  cancelAnimationFrame(frame);
  tick();
};
audio.onpause = () => {
  cancelAnimationFrame(frame);
  render();
  play.classList.remove("playing");
  play.setAttribute("aria-label", "Play passage");
  statusLine.textContent = "Paused. Choose a word or press play to resume.";
};
audio.onended = () => {
  started = false;
  statusLine.textContent = "Finished. Press play to hear it again.";
  play.setAttribute("aria-label", "Replay passage");
};
audio.onseeked = render;
audio.onerror = failed;
play.onclick = toggle;
one("#prev").onclick = () => jump(-1);
one("#next").onclick = () => jump(1);
speed.oninput = () => {
  audio.playbackRate = Number(speed.value);
  one("#multiplier").textContent = speed.value + "×";
  speed.setAttribute("aria-valuetext", speed.value + " times normal speed");
  count("speed");
};
document.addEventListener("keydown", (event) => {
  if (event.target !== document.body || event.altKey || event.ctrlKey || event.metaKey ||
      one(".reader").getBoundingClientRect().bottom < 0) return;
  if (event.key === " ") {
    event.preventDefault();
    if (!event.repeat) toggle();
  }
  if (event.key === "ArrowLeft") jump(-1);
  if (event.key === "ArrowRight") jump(1);
});

render();
audio.controls = false;
one("#transport").hidden = false;
if (audio.error) failed();

const copy = one("#copy");
copy.hidden = false;
copy.onclick = async () => {
  const code = one("code");
  try {
    await navigator.clipboard.writeText(code.textContent);
    one("#clipboard").textContent = "Copied the Homebrew command.";
    count("install");
  } catch {
    const range = document.createRange();
    range.selectNodeContents(code);
    const selection = getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    one("#clipboard").textContent = "Copy the selected command.";
  }
};
