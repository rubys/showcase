import { Controller } from "@hotwired/stimulus";
import * as pdfjsLib from "pdfjs-dist";

const HANDLE = 10;
const LEAST = { width: 50, height: 20 };

// Connects to data-controller="certificate-preview"
//
// The fields are in points, from the bottom left of the page to the bottom left of the box, whatever kind
// of template it is. app/typst/certificates.typ puts names in the same place.
export default class extends Controller {
  static targets = [
    "canvas", "fileInput", "x", "y", "width", "height",
    "fontSize", "fontColor", "sampleName", "pages"
  ];

  static values = {
    paper: { type: String, default: "letter" }
  };

  connect() {
    // Set up PDF.js worker
    pdfjsLib.GlobalWorkerOptions.workerSrc =
      "https://cdn.jsdelivr.net/npm/pdfjs-dist@4.0.379/build/pdf.worker.min.mjs";

    this.template = null; // a canvas with the template alone
    this.scale = 1; // canvas pixels to a point
    this.grip = null; // what's being moved, and from where

    this.listeners = {
      pointerdown: event => this.press(event),
      pointermove: event => this.move(event),
      pointerup: () => { this.grip = null; },
      pointercancel: () => { this.grip = null; }
    };

    for (const [name, listener] of Object.entries(this.listeners)) {
      this.canvasTarget.addEventListener(name, listener);
    }

    // A finger on the box moves the box, and elsewhere scrolls the page.
    this.touch = event => { if (this.part(event.touches[0])) event.preventDefault(); };
    this.canvasTarget.addEventListener("touchstart", this.touch, { passive: false });
  }

  disconnect() {
    for (const [name, listener] of Object.entries(this.listeners)) {
      this.canvasTarget.removeEventListener(name, listener);
    }
    this.canvasTarget.removeEventListener("touchstart", this.touch);
  }

  async fileSelected(event) {
    const file = event.target.files[0];
    if (!file) return;

    const template = document.createElement("canvas");
    let scale, pages = 1;

    try {
      if (file.type === "application/pdf") {
        const pdf = await pdfjsLib.getDocument({ data: await file.arrayBuffer() }).promise;
        const page = await pdf.getPage(1);
        scale = 1.5;
        const viewport = page.getViewport({ scale });
        template.width = viewport.width;
        template.height = viewport.height;
        await page.render({ canvasContext: template.getContext("2d"), viewport }).promise;
        pages = pdf.numPages;
      } else if (file.type.startsWith("image/")) {
        const image = new Image();
        image.src = URL.createObjectURL(file);
        await image.decode();
        const shrink = Math.min(1, 1200 / image.naturalWidth);
        template.width = image.naturalWidth * shrink;
        template.height = image.naturalHeight * shrink;
        template.getContext("2d").drawImage(image, 0, 0, template.width, template.height);
        URL.revokeObjectURL(image.src);
        scale = template.width / this.pictureWidth(image.naturalWidth, image.naturalHeight);
      } else {
        return;
      }
    } catch (error) {
      console.warn("certificate template:", error);
      return;
    }

    // Unless another was chosen meanwhile.
    if (event.target.files[0] !== file) return;

    this.template = template;
    this.scale = scale;
    this.pagesTarget.value = pages;
    this.canvasTarget.width = template.width;
    this.canvasTarget.height = template.height;
    this.updatePreview();
  }

  // A picture is as large as fits the paper, whichever way up.
  pictureWidth(width, height) {
    const paper = /^a/i.test(this.paperValue) ? [595.28, 841.89] : [612, 792];
    const [across, down] = width > height ? [paper[1], paper[0]] : paper;
    return width * Math.min(across / width, down / height);
  }

  // Where the box is on the canvas.
  box() {
    const field = target => (parseInt(target.value) || 0) * this.scale;
    const width = field(this.widthTarget);
    const height = field(this.heightTarget);
    return {
      left: field(this.xTarget),
      top: this.canvasTarget.height - field(this.yTarget) - height,
      width, height
    };
  }

  place({ left, top, width, height }) {
    const points = number => Math.round(number / this.scale);
    this.xTarget.value = Math.max(0, points(left));
    this.widthTarget.value = points(width);
    this.heightTarget.value = points(height);
    this.yTarget.value = Math.max(0, points(this.canvasTarget.height - top - height));
    this.updatePreview();
  }

  updatePreview() {
    if (!this.template) return;

    const context = this.canvasTarget.getContext("2d");
    const { left, top, width, height } = this.box();

    context.clearRect(0, 0, this.canvasTarget.width, this.canvasTarget.height);
    context.drawImage(this.template, 0, 0);

    context.fillStyle = "rgba(255, 165, 0, 0.3)";
    context.fillRect(left, top, width, height);
    context.strokeStyle = "orange";
    context.lineWidth = 2;
    context.strokeRect(left, top, width, height);

    // Smaller if that's what it takes to fit.
    const name = this.sampleNameTarget.value || "Student Name";
    let size = (parseInt(this.fontSizeTarget.value) || 1) * this.scale;
    const font = () => { context.font = `bold ${size}px "Times New Roman", Times, serif`; };
    font();
    const needed = context.measureText(name).width;
    if (needed > width) { size *= width / needed; font(); }

    context.fillStyle = `rgb(${this.fontColorTarget.value.split(" ").join(", ")})`;
    context.textAlign = "center";
    context.textBaseline = "middle";
    context.fillText(name, left + width / 2, top + height / 2);

    context.fillStyle = "orange";
    context.fillRect(left + width - HANDLE, top + height - HANDLE, HANDLE, HANDLE);
  }

  // Where on the canvas, which may be shown smaller than it is.
  point(event) {
    const shown = this.canvasTarget.getBoundingClientRect();
    return {
      x: (event.clientX - shown.left) * this.canvasTarget.width / shown.width,
      y: (event.clientY - shown.top) * this.canvasTarget.height / shown.height
    };
  }

  // What's there: the box, its corner, or nothing.
  part(event) {
    if (!this.template) return null;

    const { x, y } = this.point(event);
    const { left, top, width, height } = this.box();
    const right = left + width;
    const bottom = top + height;

    // The corner is easier to catch than it looks, as fingers are wider than that.
    const near = event.pointerType === "mouse" ? HANDLE : 2 * HANDLE;
    if (Math.abs(x - right) <= near && Math.abs(y - bottom) <= near) return "corner";
    if (x >= left && x <= right && y >= top && y <= bottom) return "box";
    return null;
  }

  press(event) {
    const part = this.part(event);
    if (!part) return;

    this.grip = { part, from: this.point(event), box: this.box() };
    this.canvasTarget.setPointerCapture(event.pointerId);
  }

  move(event) {
    if (!this.grip) {
      this.canvasTarget.style.cursor = { corner: "nwse-resize", box: "move" }[this.part(event)] || "default";
      return;
    }

    const { x, y } = this.point(event);
    const { part, from, box } = this.grip;
    const dx = x - from.x;
    const dy = y - from.y;

    // The top left stays where it is while the corner's moved.
    this.place(part === "corner" ? {
      ...box,
      width: Math.max(LEAST.width, box.width + dx),
      height: Math.max(LEAST.height, box.height + dy)
    } : { ...box, left: box.left + dx, top: box.top + dy });
  }
}
