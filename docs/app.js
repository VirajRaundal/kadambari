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

  // Interactive hero reader preview controls
  const phoneScreen = document.getElementById('preview-screen');
  const readerBody = document.getElementById('preview-body');
  const xrayOverlay = document.getElementById('xray-overlay');
  const xrayToggleBtn = document.getElementById('xray-toggle-btn');

  document.querySelectorAll('[data-theme-choice]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const choice = btn.getAttribute('data-theme-choice');
      if (phoneScreen && choice) {
        phoneScreen.setAttribute('data-reader-theme', choice);
      }
      document.querySelectorAll('[data-theme-choice]').forEach((b) =>
        b.classList.toggle('active', b === btn)
      );
    });
  });

  document.querySelectorAll('[data-font-choice]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const choice = btn.getAttribute('data-font-choice');
      if (readerBody && choice) {
        readerBody.setAttribute('data-reader-font', choice);
      }
      document.querySelectorAll('[data-font-choice]').forEach((b) =>
        b.classList.toggle('active', b === btn)
      );
    });
  });

  xrayToggleBtn?.addEventListener('click', () => {
    const isOpen = xrayOverlay?.classList.toggle('visible');
    xrayToggleBtn.classList.toggle('active', Boolean(isOpen));
    xrayToggleBtn.textContent = isOpen ? 'Exit X-Ray Peek' : 'Two-Finger X-Ray Peek';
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
