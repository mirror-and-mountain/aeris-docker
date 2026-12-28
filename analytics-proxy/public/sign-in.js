(async () => {
    const code = window.location.hash.slice(1);
    // Drop the one-time code from the address bar and history before redeeming it.
    window.history.replaceState(null, '', window.location.pathname);

    const fail = () => {
        document.getElementById('status').textContent = 'This analytics link has expired. Return to Aeris and open analytics again.';
        document.getElementById('return').hidden = false;
    };

    if (!/^[A-Za-z0-9]{43}$/.test(code)) {
        fail();
        return;
    }

    try {
        const response = await fetch('/aeris/redeem', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
            body: JSON.stringify({ code }),
            credentials: 'omit',
            cache: 'no-store',
        });
        const session = response.ok ? await response.json() : null;
        if (typeof session?.token !== 'string' || typeof session?.url !== 'string' || !/^\/websites\/[A-Za-z0-9-]+$/.test(session.url)) {
            fail();
            return;
        }
        // Umami reads its dashboard session from this JSON-encoded key.
        window.localStorage.setItem('umami.auth', JSON.stringify(session.token));
        window.location.replace(session.url);
    } catch {
        fail();
    }
})();
