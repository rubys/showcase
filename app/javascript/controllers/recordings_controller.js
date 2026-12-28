import { Controller } from "@hotwired/stimulus"

// The microphone stays on from one heat to the next, so that the browser asks for it only once.
let microphone = null;
let listening = 0;

// Connects to data-controller="recordings"
export default class extends Controller {
  connect() {
    listening++;
    // Coming back to this page asks for it again, with the recordings there are by then.
    window.Turbo?.cache?.exemptPageFromCache();

    this.recordButton = this.element.querySelector(".record");
    this.stopButton = this.element.querySelector(".stop");
    this.couples = this.element.querySelector("#subject-select");
    this.clips = this.element.querySelector(".sound-clips");
    this.canvas = this.element.querySelector(".visualizer");

    this.recordButton.disabled = true;
    this.stopButton.disabled = true;
    this.recordButton.addEventListener("click", this.start);
    this.stopButton.addEventListener("click", this.stop);
    document.addEventListener("turbo:before-visit", this.leaving);
    window.addEventListener("beforeunload", this.closing);
    window.addEventListener("resize", this.resize);
    this.resize();
    this.open();
  }

  disconnect() {
    listening--;
    document.removeEventListener("turbo:before-visit", this.leaving);
    window.removeEventListener("beforeunload", this.closing);
    window.removeEventListener("resize", this.resize);
    cancelAnimationFrame(this.frame);
    this.audioContext?.close();
    // What was being recorded is still saved, for the couple it was started for.
    this.stop();

    // Unless this was to go to another heat
    setTimeout(() => {
      if (listening > 0 || !microphone) return;
      microphone.getTracks().forEach(track => track.stop());
      microphone = null;
    }, 2000);
  }

  async open() {
    if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
      alert("Audio recording not supported in this browser!");
      return;
    }

    try {
      if (!microphone?.active) microphone = await navigator.mediaDevices.getUserMedia({ audio: true });
    } catch (error) {
      alert("Error accessing microphone: " + error);
      return;
    }

    if (!this.element.isConnected) return;
    this.recordButton.disabled = false;
    this.visualize(microphone);
  }

  start = () => {
    const couple = this.couples.selectedOptions[0];
    if (!couple) {
      alert("Please select a couple to record first.");
      return;
    }

    const chunks = [];
    const recorder = new MediaRecorder(microphone, {
      mimeType: MediaRecorder.isTypeSupported("audio/mp4") ? "audio/mp4" : "audio/webm; codecs=opus"
    });
    recorder.ondataavailable = event => chunks.push(event.data);
    recorder.onstop = () => this.keep(couple, new Blob(chunks, { type: recorder.mimeType }));
    recorder.start();

    this.recorder = recorder;
    this.recordButton.style.background = "red";
    this.recordButton.disabled = true;
    this.stopButton.disabled = false;
    this.couples.disabled = true;
  }

  stop = () => {
    if (!this.recorder) return;
    if (this.recorder.state !== "inactive") this.recorder.stop();
    this.recorder = null;

    this.recordButton.style.background = "";
    this.recordButton.disabled = false;
    this.stopButton.disabled = true;
    this.couples.disabled = false;
  }

  // Shows a recording and saves it. It can still be played, and saved again, if that doesn't work.
  keep(couple, blob) {
    const clip = document.createElement("article");
    clip.className = "clip";
    clip.dataset.heat = couple.value;

    const audio = document.createElement("audio");
    audio.controls = true;
    audio.src = URL.createObjectURL(blob);

    const label = document.createElement("p");
    label.textContent = couple.text;

    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "delete";
    remove.textContent = "Delete";
    remove.addEventListener("click", () => this.remove(clip));

    clip.append(audio, label, remove);
    this.clips.append(clip);
    this.save(clip, couple, blob);
  }

  async save(clip, couple, blob) {
    clip.dataset.unsaved = "true";
    clip.style.opacity = 0.5;
    clip.querySelector(".unsaved")?.remove();

    try {
      const response = await fetch(couple.dataset.uploadPath, {
        method: "POST",
        body: blob,
        headers: this.headers({ "Content-Type": blob.type, "Accept": "application/json" })
      });
      if (!response.ok) throw new Error(response.status);
      const saved = await response.json();

      delete clip.dataset.unsaved;
      clip.dataset.path = saved.path;

      // A couple has one recording by each judge: the last.
      for (const other of this.clips.querySelectorAll(".clip")) {
        if (other !== clip && other.dataset.heat === couple.value) other.remove();
      }
    } catch (error) {
      console.error("Error saving recording:", error);
      const problem = document.createElement("div");
      problem.className = "unsaved text-red-600";
      problem.textContent = "This recording hasn't been saved. ";
      const again = document.createElement("button");
      again.type = "button";
      again.className = "underline";
      again.textContent = "Try again";
      again.addEventListener("click", () => this.save(clip, couple, blob));
      problem.append(again);
      clip.append(problem);
      if (!this.element.isConnected) alert(`The recording for ${couple.text.trim()} couldn't be saved.`);
    }

    clip.style.opacity = 1;
  }

  // The Delete button of a recording that was here when the page was opened
  deleteRecording(event) {
    event.preventDefault();
    this.remove(event.target.closest(".clip"));
  }

  async remove(clip) {
    if (!confirm("Are you sure you want to delete this recording?")) return;

    const path = clip.dataset.path;
    if (path) {
      try {
        const response = await fetch(path, { method: "DELETE", headers: this.headers({ "Accept": "application/json" }) });
        if (!response.ok) throw new Error(response.status);
      } catch (error) {
        console.error("Error deleting recording:", error);
        alert("Failed to delete recording. Please try again.");
        return;
      }
    }

    clip.remove();
  }

  headers(headers) {
    const token = document.querySelector('meta[name="csrf-token"]')?.content || "";
    return window.inject_region({ "X-CSRF-Token": token, ...headers });
  }

  unsaved() {
    return this.clips.querySelector("[data-unsaved]");
  }

  leaving = event => {
    if (this.unsaved() && !confirm("A recording hasn't been saved. Leave anyway?")) event.preventDefault();
  }

  closing = event => {
    if (this.recorder || this.unsaved()) event.preventDefault();
  }

  resize = () => {
    this.canvas.width = this.canvas.parentElement.offsetWidth;
  }

  visualize(stream) {
    const canvas = this.canvas;
    const context = canvas.getContext("2d");
    this.audioContext = new AudioContext();
    const analyser = this.audioContext.createAnalyser();
    analyser.fftSize = 2048;
    const data = new Uint8Array(analyser.frequencyBinCount);
    this.audioContext.createMediaStreamSource(stream).connect(analyser);

    const draw = () => {
      this.frame = requestAnimationFrame(draw);
      analyser.getByteTimeDomainData(data);

      context.fillStyle = "rgb(200, 200, 200)";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.lineWidth = 2;
      context.strokeStyle = "rgb(0, 0, 0)";
      context.beginPath();
      data.forEach((value, i) => {
        const x = i * canvas.width / data.length;
        const y = value / 128 * canvas.height / 2;
        if (i === 0) context.moveTo(x, y); else context.lineTo(x, y);
      });
      context.lineTo(canvas.width, canvas.height / 2);
      context.stroke();
    };

    draw();
  }
}
