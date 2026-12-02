(() => {
  let pendingPrompt;
  let installed = false;
  const standalone = () => installed ||
    window.matchMedia("(display-mode: standalone)").matches ||
    window.navigator.standalone === true;

  window.addEventListener("beforeinstallprompt", (event) => {
    event.preventDefault();
    pendingPrompt = event;
  });

  window.addEventListener("appinstalled", () => {
    installed = true;
    pendingPrompt = undefined;
  });

  window.bakeryPwa = {
    available: () => !standalone(),
    install: async () => {
      if (standalone()) return "installed";
      if (pendingPrompt) {
        const prompt = pendingPrompt;
        pendingPrompt = undefined;
        try {
          await prompt.prompt();
          const choice = await prompt.userChoice;
          if (choice.outcome === "accepted") installed = true;
          return choice.outcome;
        } catch {
          return "manual";
        }
      }
      const { userAgent, platform, maxTouchPoints } = window.navigator;
      return /iPhone|iPad|iPod/i.test(userAgent) ||
        (platform === "MacIntel" && maxTouchPoints > 1) ? "ios" : "manual";
    }
  };

  if ("serviceWorker" in navigator && window.isSecureContext) {
    window.addEventListener("load", () => {
      navigator.serviceWorker.register(new URL("bakery-worker.js", document.baseURI))
        .catch(() => { /* Browsing and checkout still work without a service worker. */ });
    }, { once: true });
  }
})();
