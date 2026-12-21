(() => {
  const storageKey = "mufiz-theme";
  const system = matchMedia("(prefers-color-scheme: dark)");
  const root = document.documentElement;
  const localFile = location.protocol === "file:";
  const fileTheme = localFile ? new URLSearchParams(location.search).get("theme") : null;
  let preference = fileTheme === "light" || fileTheme === "dark" ? fileTheme : readPreference();
  let toggle;

  function readPreference() {
    try {
      const value = localStorage.getItem(storageKey);
      return value === "light" || value === "dark" ? value : null;
    } catch {
      return null;
    }
  }

  function applyTheme() {
    const dark = preference === "dark" || (preference === null && system.matches);
    root.dataset.theme = dark ? "dark" : "light";
    toggle?.setAttribute("aria-pressed", String(dark));
  }

  applyTheme();
  system.addEventListener("change", applyTheme);
  window.addEventListener("storage", (event) => {
    if (event.key !== storageKey && event.key !== null) return;
    preference = readPreference();
    applyTheme();
  });

  function updateLocalLinks() {
    // File URLs can have separate storage for each page.
    if (!localFile || preference === null) return;
    const links = document.querySelectorAll(".doc-brand, .breadcrumb, .module-list a, .item-name a");
    for (const link of links) {
      const target = new URL(link.href);
      if (target.protocol !== "file:" || !target.pathname.endsWith(".html") ||
          link.getAttribute("href").startsWith("#")) continue;
      target.searchParams.set("theme", preference);
      link.href = target.href;
    }
  }

  document.addEventListener("DOMContentLoaded", () => {
    toggle = document.querySelector(".theme-toggle");
    if (!toggle) return;
    toggle.addEventListener("click", () => {
      preference = root.dataset.theme === "dark" ? "light" : "dark";
      try {
        localStorage.setItem(storageKey, preference);
      } catch {
        // The theme still switches on this page if storage is unavailable.
      }
      applyTheme();
      updateLocalLinks();
    });
    applyTheme();
    updateLocalLinks();
    toggle.hidden = false;
  });
})();
