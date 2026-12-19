const CACHE = "eddyline-shell-v23";
const SHELL = [
  "./",
  "./index.html",
  "./site.webmanifest",
  "./favicon.ico",
  "./favicon.svg",
  "./favicon-96x96.png",
  "./apple-touch-icon.png",
  "./web-app-manifest-192x192.png",
  "./web-app-manifest-512x512.png",
  "./kayak-badge5.png",
  "./kayak-icon.png",
  "./kayak-icon-v2.png"
];
const INDEX_URL = new URL("./index.html", self.registration.scope);

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE)
      .then((cache) => cache.addAll(SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((key) => key !== CACHE).map((key) => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  const acceptsHtml = (request.headers.get("accept") || "").includes("text/html");
  if (request.mode === "navigate" || acceptsHtml) {
    event.respondWith(
      fetch(request)
        .then((response) => {
          if (!response.ok) return response;
          return caches.open(CACHE)
            .then((cache) => cache.put(INDEX_URL, response.clone()))
            .then(() => response, () => response);
        })
        .catch(() => caches.match(INDEX_URL))
    );
    return;
  }

  event.respondWith(
    caches.match(request).then((cached) => {
      if (cached) return cached;
      return fetch(request).then((response) => {
        if (!response.ok) return response;
        return caches.open(CACHE)
          .then((cache) => cache.put(request, response.clone()))
          .then(() => response, () => response);
      });
    })
  );
});

self.addEventListener("push", (event) => {
  let data = { title: "Eddyline", body: "You have a new message." };
  if (event.data) {
    try {
      data = { ...data, ...event.data.json() };
    } catch (e) {
      data.body = event.data.text();
    }
  }
  const context = data.data && typeof data.data === "object" ? data.data : data;
  const chat = {
    clubId: context.clubId || "",
    threadId: context.threadId || "",
    senderId: context.senderId || "",
    messageId: context.messageId || ""
  };
  const rawUrl = context.url || data.url || "./";
  const safeUrl = rawUrl.startsWith("/") ? "." + rawUrl : rawUrl;

  event.waitUntil(
    self.registration.showNotification(data.title, {
      body: data.body,
      icon: "./kayak-icon-v2.png",
      badge: "./kayak-badge5.png",
      tag: chat.threadId ? "chat:" + chat.threadId : undefined,
      data: { url: safeUrl, ...chat }
    })
  );
});

function chatDeepLink(data) {
  const params = new URLSearchParams({ view: "chat" });
  if (data.clubId) params.set("club", data.clubId);
  if (data.threadId) params.set("thread", data.threadId);
  if (data.senderId) params.set("sender", data.senderId);
  if (data.messageId) params.set("msg", data.messageId);
  return new URL("./?" + params.toString(), self.registration.scope).href;
}

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const data = event.notification.data || {};
  const isChat = !!data.threadId;
  const rawUrl = (data && data.url) ? data.url : "./";
  const safeUrl = rawUrl.startsWith("/") ? "." + rawUrl : rawUrl;
  const targetUrl = isChat
    ? chatDeepLink(data)
    : new URL(safeUrl, self.registration.scope).href;

  event.waitUntil(
    clients.matchAll({ type: "window", includeUncontrolled: true }).then(async (windowClients) => {
      if (isChat) {
        const appClients = windowClients.filter((client) => client.url.startsWith(self.registration.scope));
        const client = appClients.find((c) => c.focused) || appClients.find((c) => c.visibilityState === "visible") || appClients[0];
        if (client) {
          const focused = "focus" in client ? await client.focus().catch(() => client) : client;
          (focused || client).postMessage({
            type: "OPEN_CHAT",
            clubId: data.clubId || "",
            threadId: data.threadId,
            senderId: data.senderId || "",
            messageId: data.messageId || ""
          });
          return;
        }
        if (clients.openWindow) return clients.openWindow(targetUrl);
        return;
      }
      for (const client of windowClients) {
        if (client.url === targetUrl && "focus" in client) {
          return client.focus();
        }
      }
      if (clients.openWindow) {
        return clients.openWindow(targetUrl);
      }
    })
  );
});
