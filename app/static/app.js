"use strict";
const $ = (id) => document.getElementById(id);
const money = (cents) => new Intl.NumberFormat("es-CA", {style: "currency", currency: "CAD"}).format(cents / 100);
let cart = [];
let garage = [];
let pendingKey = null;
let busy = false;
const escapeHTML = (s) => String(s).replace(/[&<>"']/g, (c) => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"}[c]));
const message = (text, error = false) => { $("message").textContent = text; $("message").className = error ? "error" : ""; };
async function api(path, options = {}) {
  const response = await fetch(path, {headers: {"Content-Type": "application/json"}, ...options});
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || "No fue posible completar la solicitud.");
  return data;
}
function showTab(name) {
  document.querySelectorAll(".tab").forEach((el) => { el.hidden = el.id !== name; });
  document.querySelectorAll("[data-tab]").forEach((el) => el.classList.toggle("active", el.dataset.tab === name));
}
function carArt(car) {
  const colors = {Azul: "#548ba3", Rojo: "#bd605d", Gris: "#8a989f", Verde: "#6d9988", Blanco: "#cbd8dd", Negro: "#455d6e", Plata: "#a9b8c2"};
  const color = colors[car.color] || "#659c94";
  return `<svg viewBox="0 0 360 160" aria-hidden="true"><ellipse cx="180" cy="132" rx="145" ry="10" fill="#cfdddf"/><path d="M26 112 L36 80 L95 70 L133 34 L227 34 L273 73 L317 85 L333 116 L323 128 L33 128Z" fill="${color}"/><path d="M110 70 L140 43 L179 43 L179 70Z M188 43 L222 43 L254 70 L188 70Z" fill="#294a5b"/><path d="M43 87L83 84L79 95L38 99Z M282 83L309 91L317 101L285 96Z" fill="#f6e8b3"/><g fill="#253b47"><circle cx="91" cy="125" r="24"/><circle cx="272" cy="125" r="24"/></g><g fill="#aebfc6"><circle cx="91" cy="125" r="12"/><circle cx="272" cy="125" r="12"/></g></svg>`;
}
function productCard(p) {
  const car = p.kind === "car";
  const meta = car ? `${p.year} · ${p.km.toLocaleString()} km · ${p.transmission}` : `${p.category} · SKU ${p.sku} · ${p.stock} disponibles`;
  return `<article class="card"><div class="card-art"><span class="badge">${car ? escapeHTML(p.fuel) : "REPUESTO DEMO"}</span>${car ? carArt(p) : '<span class="part-icon" aria-hidden="true">⚙</span>'}</div><div class="card-body"><h3>${escapeHTML(p.name)}</h3><p class="meta">${escapeHTML(meta)}</p><p class="price">${money(p.price_cents)} <small>CAD</small></p><p class="meta">${car ? escapeHTML(p.warranty) : escapeHTML(p.make === "*" ? "Compatibilidad universal ilustrativa" : `${p.make} ${p.model} ${p.year_from}-${p.year_to}`)}</p><div class="card-bottom"><span class="meta">${car ? "Toronto · Disponible" : "Recogida en sucursal demo"}</span><button data-add="${p.id}">Agregar +</button></div></div></article>`;
}
let displayedProducts = new Map();
async function loadCatalog(kind = "car") {
  const form = $(kind === "car" ? "car-filters" : "part-filters");
  const query = new URLSearchParams({kind});
  for (const [key, value] of new FormData(form)) if (value) query.set(key, value);
  if (kind === "part" && $("fitment").value) {
    const v = garage.find((v) => v.id === $("fitment").value).product;
    for (const key of ["make", "model", "year"]) query.set(key, v[key]);
  }
  const products = await api(`/api/catalog?${query}`);
  products.forEach((p) => displayedProducts.set(p.id, p));
  $(kind === "car" ? "car-grid" : "part-grid").innerHTML = products.map(productCard).join("") || '<p class="empty">No hay resultados para estos filtros.</p>';
  if (kind === "car") $("car-count").textContent = `${products.length} autos disponibles`;
}
function renderCart() {
  $("cart-nav").textContent = `Carrito (${cart.reduce((n, p) => n + p.quantity, 0)})`;
  $("cart-lines").innerHTML = cart.map((p) => `<div class="row"><span><strong>${escapeHTML(p.name)}</strong><br>${p.quantity} × ${money(p.price_cents)}</span><strong>${money(p.quantity * p.price_cents)}</strong><button data-remove="${p.id}">Quitar</button></div>`).join("") || '<p class="empty">Tu carrito esta esperando el proximo viaje.</p>';
  $("total").textContent = `Total: ${money(cart.reduce((n, p) => n + p.price_cents * p.quantity, 0))} CAD`;
  $("checkout").disabled = busy || !cart.length;
}
async function loadGarage() {
  garage = await api("/api/garage");
  $("garage-grid").innerHTML = garage.map((v) => `<article class="card"><div class="card-art">${carArt(v.product)}</div><div class="card-body"><h3>${escapeHTML(v.product.name)}</h3><p class="meta">${v.product.year} · VIN ficticio: ${escapeHTML(v.vin)}</p><strong>Listo para tu proximo servicio</strong></div></article>`).join("");
  const options = garage.map((v) => `<option value="${v.id}">${escapeHTML(v.product.name)} (${v.product.year})</option>`).join("");
  $("vehicle").innerHTML = options;
  const selected = $("fitment").value;
  $("fitment").innerHTML = '<option value="">Ver todos los repuestos</option>' + options;
  if (garage.some((v) => v.id === selected)) $("fitment").value = selected;
  const appointments = await api("/api/appointments");
  $("appointments").innerHTML = appointments.map((a) => `<div class="row"><span><strong>${escapeHTML(a.service_name)}</strong><br>${escapeHTML(garage.find((v) => v.id === a.vehicle_id)?.product.name || "")} · ${new Date(a.starts_at).toLocaleString("es-CA", {timeZone: "America/Toronto"})} (Toronto)</span><span>${a.status}</span>${a.status === "programada" ? `<button data-cancel="${a.id}">Cancelar cita</button>` : ""}</div>`).join("") || '<p class="empty">Aun no hay citas.</p>';
  const orders = await api("/api/orders");
  $("orders").innerHTML = orders.map((o) => `<div class="row"><span>Pedido ${o.id.slice(0, 8)} · Pago simulado</span><strong>${money(o.total_cents)}</strong></div>`).join("") || '<p class="empty">Aun no hay pedidos.</p>';
}
document.addEventListener("click", async (event) => {
  const button = event.target.closest("button");
  if (!button) return;
  try {
    if (button.dataset.tab) { showTab(button.dataset.tab); if (button.dataset.tab === "garage") await loadGarage(); }
    if (button.dataset.add && !busy) {
      const p = displayedProducts.get(Number(button.dataset.add));
      const existing = cart.find((line) => line.id === p.id);
      if (existing && (p.kind === "car" || existing.quantity >= Math.min(p.stock, 20))) throw new Error("Cantidad maxima alcanzada.");
      if (existing) existing.quantity++; else cart.push({...p, quantity: 1});
      pendingKey = null;
      renderCart();
      message(`${p.name} agregado al carrito.`);
    }
    if (button.dataset.remove && !busy) {
      cart = cart.filter((p) => p.id !== Number(button.dataset.remove)); pendingKey = null; renderCart();
    }
    if (button.dataset.cancel) {
      button.disabled = true;
      await api(`/api/appointments/${button.dataset.cancel}`, {method: "DELETE"});
      message("Cita cancelada; el cupo vuelve a estar disponible."); await loadGarage();
    }
  } catch (error) { message(error.message, true); button.disabled = false; }
});
$("explore").addEventListener("click", () => { showTab("cars"); $("car-filters").scrollIntoView({behavior: "smooth"}); });
for (const [id, kind] of [["car-filters", "car"], ["part-filters", "part"]]) {
  $(id).addEventListener("submit", (event) => { event.preventDefault(); loadCatalog(kind).catch((e) => message(e.message, true)); });
}
$("booking").addEventListener("submit", async (event) => {
  event.preventDefault();
  const button = event.submitter;
  button.disabled = true;
  try {
    await api("/api/appointments", {method: "POST", body: JSON.stringify({vehicle_id: $("vehicle").value, service: $("service").value, starts_at: new Date($("starts-at").value).toISOString()})});
    message("Mantenimiento programado."); await loadGarage();
  } catch (error) { message(error.message, true); } finally { button.disabled = false; }
});
function uuid() {
  // crypto.randomUUID is unavailable on public HTTP origins.
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
  const h = Array.from(b, (n) => n.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0,8)}-${h.slice(8,12)}-${h.slice(12,16)}-${h.slice(16,20)}-${h.slice(20)}`;
}
$("checkout").addEventListener("click", async () => {
  if (busy || !cart.length) return;
  busy = true; pendingKey ||= uuid(); renderCart();
  try {
    const result = await api("/api/orders", {method: "POST", body: JSON.stringify({request_key: pendingKey, items: cart.map((p) => ({product_id: p.id, quantity: p.quantity}))})});
    cart = []; pendingKey = null;
    message(`Pedido ${result.id.slice(0, 8)} confirmado: ${money(result.total_cents)} CAD. Pago simulado.`);
    await Promise.all([loadCatalog("car"), loadCatalog("part"), loadGarage()]);
  } catch (error) { message(error.message, true); } finally { busy = false; renderCart(); }
});
(async () => {
  try {
    const products = await api("/api/catalog");
    $("make").innerHTML += [...new Set(products.map((p) => p.make))].sort().map((m) => `<option>${escapeHTML(m)}</option>`).join("");
    await loadGarage(); await Promise.all([loadCatalog("car"), loadCatalog("part")]); renderCart();
  } catch (error) { message(`No se pudo cargar la aplicacion: ${error.message}`, true); }
})();
