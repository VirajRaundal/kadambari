(() => {
  // Site light / dark paper theme toggle
  const root = document.documentElement;
  const themeToggle = document.getElementById('site-theme-toggle');
  const savedTheme = localStorage.getItem('vellum-site-theme');
  if (savedTheme === 'dark') {
    root.setAttribute('data-site-theme', 'dark');
    if (themeToggle) themeToggle.textContent = 'Paper Mode';
  }

  themeToggle?.addEventListener('click', () => {
    const isDark = root.getAttribute('data-site-theme') === 'dark';
    if (isDark) {
      root.removeAttribute('data-site-theme');
      localStorage.setItem('vellum-site-theme', 'light');
      themeToggle.textContent = 'Night Mode';
    } else {
      root.setAttribute('data-site-theme', 'dark');
      localStorage.setItem('vellum-site-theme', 'dark');
      themeToggle.textContent = 'Paper Mode';
    }
  });

  // Real Android device screenshot gallery inside the hero phone frame
  const previewImg = document.getElementById('preview-screenshot');
  const previewCaption = document.getElementById('preview-caption');
  const shotMap = {
    reader: {
      src: 'assets/screen-reader.webp',
      alt: 'Vellum reflowed book reader showing clean typeset prose and minimal footer',
      caption: 'Reflow Reader — native TextPainter canvas with subtle bottom controls button',
    },
    library: {
      src: 'assets/screen-library.webp',
      alt: 'Vellum Library screen showing Shelves, Currently Reading, and View & Sort controls',
      caption: 'Library — custom shelves, Currently Reading grid, and unified View & Sort menu',
    },
    hud: {
      src: 'assets/screen-hud.webp',
      alt: 'Vellum Reader HUD with chapter scrubber, Table of Contents, Search, Reflow Studio, and X-Ray buttons',
      caption: 'Reader Controls — chapter progress slider, Reflow Studio, Search, and X-Ray shortcut',
    },
    typography: {
      src: 'assets/screen-typography.webp',
      alt: 'Vellum Typography sheet with theme swatches, 10 bundled fonts, sliders, and turn/direction toggles',
      caption: 'Typography Studio — presets, custom hex themes, 10 fonts, curl/scroll & RTL',
    },
    xray: {
      src: 'assets/screen-xray.webp',
      alt: 'Vellum X-Ray Source Peek displaying original PDF page 97 with highlighted paragraph box',
      caption: 'X-Ray Source Peek — spotlight exact paragraph on the origin PDF page',
    },
  };

  document.querySelectorAll('[data-screen-shot]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const key = btn.getAttribute('data-screen-shot');
      const entry = key ? shotMap[key] : null;
      if (!entry || !previewImg) return;
      previewImg.src = entry.src;
      previewImg.alt = entry.alt;
      if (previewCaption) previewCaption.textContent = entry.caption;
      document.querySelectorAll('[data-screen-shot]').forEach((b) =>
        b.classList.toggle('active', b === btn)
      );
    });
  });

  // Open-source guide tabs
  document.querySelectorAll('.guide-tab').forEach((tab) => {
    tab.addEventListener('click', () => {
      const targetId = tab.getAttribute('data-panel');
      document.querySelectorAll('.guide-tab').forEach((t) =>
        t.classList.toggle('active', t === tab)
      );
      document.querySelectorAll('.guide-panel').forEach((p) =>
        p.classList.toggle('active', p.id === targetId)
      );
    });
  });

  // Clipboard copy buttons for shell commands
  document.querySelectorAll('.copy-btn').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const code = btn.parentElement?.querySelector('pre')?.textContent ?? '';
      try {
        await navigator.clipboard.writeText(code.trim());
        const prev = btn.textContent;
        btn.textContent = 'Copied';
        setTimeout(() => {
          btn.textContent = prev;
        }, 1600);
      } catch {
        btn.textContent = 'Select & Copy';
      }
    });
  });
})();
