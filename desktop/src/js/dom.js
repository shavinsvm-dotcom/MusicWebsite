// DOM helpers shared by every screen: element building, covers, menus, modals
// and toasts.

import { icon } from './icons.js';
import { coverGradient } from './library.js';

/** Hyperscript helper: h('div', { class: 'x', onClick: fn }, child, ...). */
export function h(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key === 'class') element.className = value;
    else if (key === 'text') element.textContent = value;
    else if (key === 'html') element.innerHTML = value;
    else if (key === 'dataset') Object.assign(element.dataset, value);
    else if (key === 'style' && typeof value === 'object') {
      for (const [name, val] of Object.entries(value)) {
        if (name.startsWith('--')) element.style.setProperty(name, val);
        else element.style[name] = val;
      }
    } else if (key.startsWith('on') && typeof value === 'function') {
      element.addEventListener(key.slice(2).toLowerCase(), value);
    } else if (key === 'disabled' || key === 'checked' || key === 'selected' || key === 'autofocus' || key === 'required') {
      element[key] = Boolean(value);
      if (value) element.setAttribute(key, '');
    } else if (key === 'value') {
      element.value = value;
    } else if (key === 'attrs') {
      for (const [attr, val] of Object.entries(value)) {
        if (val !== undefined && val !== null && val !== false) element.setAttribute(attr, String(val));
      }
    } else {
      element.setAttribute(key, value === true ? '' : String(value));
    }
  }
  appendChildren(element, children);
  return element;
}

function appendChildren(element, children) {
  for (const child of children.flat(Infinity)) {
    if (child === undefined || child === null || child === false) continue;
    if (child instanceof Node) element.appendChild(child);
    else element.appendChild(document.createTextNode(String(child)));
  }
}

export function mount(parent, ...children) {
  parent.replaceChildren();
  appendChildren(parent, children);
  return parent;
}

export function iconSpan(name, size = 18, className = '') {
  const span = document.createElement('span');
  span.className = 'icon-wrap';
  span.innerHTML = icon(name, size, className);
  return span;
}

export function glassButton({ label, iconName, onClick, prominent = false, small = false, title, className = '', attrs = {} }) {
  const button = h('button', {
    class: `glass-pill is-interactive glass-btn ${prominent ? 'is-prominent' : ''} ${small ? 'is-small' : ''} ${className}`.trim(),
    attrs: { type: 'button', title: title || label || iconName || '', ...attrs },
    onClick,
  });
  if (prominent) button.classList.remove('glass-pill');
  if (iconName) button.appendChild(iconSpan(iconName, small ? 13 : 15));
  if (label) button.appendChild(h('span', { class: 'btn-label', text: label }));
  return button;
}

export function circleButton({ iconName, onClick, label, size = 38, className = '', active = false, dark = false, attrs = {} }) {
  const button = h('button', {
    class: `glass-circle is-interactive circle-btn glass-btn ${active ? 'is-active' : ''} ${className}`.trim(),
    style: { width: `${size}px`, height: `${size}px` },
    attrs: { type: 'button', 'aria-label': label || iconName, title: label || '', ...attrs },
    onClick,
  });
  button.appendChild(iconSpan(iconName, Math.round(size * 0.46)));
  return button;
}

/** Cover art: real artwork when present, otherwise the iOS two-tone gradient. */
export function cover({ title = '', artist = '', artworkURL = null, seed, radius = 10, className = '', playBadge = false, letterSize = 22 }) {
  const seedText = seed || `${title}${artist}` || 'Lilt';
  const palette = coverGradient(seedText);
  const wrap = h('div', {
    class: `cover ${className}`.trim(),
    style: {
      '--cover-from': palette.from,
      '--cover-to': palette.to,
      borderRadius: radius ? `${radius}px` : undefined,
    },
  });
  wrap.appendChild(h('span', { class: 'cover-letter', style: { fontSize: `${letterSize}px` }, text: palette.letter }));
  if (artworkURL) {
    const img = h('img', {
      class: 'cover-img',
      src: artworkURL,
      alt: '',
      loading: 'lazy',
      draggable: 'false',
      onError: () => img.remove(),
    });
    wrap.appendChild(img);
  }
  if (playBadge) {
    wrap.appendChild(h('span', { class: 'cover-play-badge row-control dark', html: icon('play', 9) }));
  }
  return wrap;
}

// ---- Menus ---------------------------------------------------------------

let activeMenu = null;

export function closeMenu() {
  if (!activeMenu) return;
  activeMenu.remove();
  activeMenu = null;
  document.removeEventListener('mousedown', onMenuOutside, true);
  document.removeEventListener('keydown', onMenuKey, true);
}

function onMenuOutside(event) {
  if (activeMenu && !activeMenu.contains(event.target)) closeMenu();
}

function onMenuKey(event) {
  if (event.key === 'Escape') closeMenu();
}

export function openMenu(anchor, items) {
  closeMenu();
  const menu = h('div', { class: 'menu glass-panel on-dark-pop', role: 'menu' });
  menu.style.background = 'var(--menu-bg)';
  for (const item of items) {
    if (!item) continue;
    if (item.divider) {
      menu.appendChild(h('div', { class: 'menu-divider' }));
      continue;
    }
    const button = h('button', {
      class: `menu-item ${item.danger ? 'is-danger' : ''}`,
      attrs: { type: 'button', role: 'menuitem' },
      disabled: Boolean(item.disabled),
      onClick: async () => {
        closeMenu();
        try {
          await item.action?.();
        } catch (error) {
          toast(error?.message || 'That action failed.', { kind: 'error' });
        }
      },
    });
    if (item.icon) button.appendChild(iconSpan(item.icon, 15));
    button.appendChild(h('span', { text: item.label }));
    if (item.checked) button.appendChild(h('span', { class: 'menu-check', html: icon('check', 14) }));
    menu.appendChild(button);
  }
  document.body.appendChild(menu);
  activeMenu = menu;

  const rect = anchor.getBoundingClientRect();
  const menuRect = menu.getBoundingClientRect();
  let left = rect.right - menuRect.width;
  let top = rect.bottom + 6;
  if (left < 10) left = 10;
  if (left + menuRect.width > window.innerWidth - 10) left = window.innerWidth - menuRect.width - 10;
  if (top + menuRect.height > window.innerHeight - 10) top = Math.max(10, rect.top - menuRect.height - 6);
  menu.style.left = `${left}px`;
  menu.style.top = `${top}px`;

  setTimeout(() => {
    document.addEventListener('mousedown', onMenuOutside, true);
    document.addEventListener('keydown', onMenuKey, true);
  }, 0);
  return menu;
}

// ---- Modals --------------------------------------------------------------

const modalStack = [];

export function openModal(content, { onClose, className = '' } = {}) {
  closeMenu();
  const root = document.getElementById('modal-root');
  const previousFocus = document.activeElement;
  const backdrop = h('div', { class: 'modal-backdrop' });
  const dialog = h('div', { class: `modal glass-panel ${className}`.trim(), attrs: { role: 'dialog', 'aria-modal': 'true' } });
  dialog.appendChild(content);
  backdrop.appendChild(dialog);
  root.appendChild(backdrop);

  let closed = false;
  const close = (result) => {
    if (closed) return;
    closed = true;
    document.removeEventListener('keydown', onKey, true);
    backdrop.classList.add('is-closing');
    setTimeout(() => backdrop.remove(), 120);
    const index = modalStack.indexOf(entry);
    if (index >= 0) modalStack.splice(index, 1);
    if (previousFocus && typeof previousFocus.focus === 'function') previousFocus.focus();
    onClose?.(result);
  };
  const onKey = (event) => {
    if (event.key === 'Escape' && modalStack[modalStack.length - 1] === entry) {
      event.preventDefault();
      close();
    }
  };
  const entry = { close, dialog };
  modalStack.push(entry);
  backdrop.addEventListener('mousedown', (event) => {
    if (event.target === backdrop) close();
  });
  document.addEventListener('keydown', onKey, true);
  requestAnimationFrame(() => dialog.classList.add('is-open'));
  return { close, dialog, backdrop };
}

export function confirmDialog({ title, message, confirmLabel = 'Confirm', cancelLabel = 'Cancel', danger = false }) {
  return new Promise((resolve) => {
    const content = h('div', { class: 'modal-content confirm-modal' },
      h('h2', { class: 'modal-title', text: title }),
      h('p', { class: 'modal-text', text: message }),
      h('div', { class: 'modal-actions' },
        h('button', { class: 'glass-pill is-interactive glass-btn', attrs: { type: 'button' }, text: cancelLabel, onClick: () => modal.close(false) }),
        h('button', { class: `glass-pill is-interactive glass-btn ${danger ? 'is-danger' : 'is-prominent'}`, attrs: { type: 'button' }, text: confirmLabel, onClick: () => modal.close(true) })
      )
    );
    const modal = openModal(content, { onClose: (value) => resolve(Boolean(value)) });
  });
}

// ---- Toasts --------------------------------------------------------------

export function toast(message, { kind = 'info', timeout = 3200 } = {}) {
  const root = document.getElementById('toasts');
  if (!root) return;
  const node = h('div', { class: `toast glass-pill on-dark-pop is-${kind}` },
    iconSpan(kind === 'error' ? 'wifi-off' : kind === 'success' ? 'check-circle' : 'info', 16),
    h('span', { text: String(message) })
  );
  root.appendChild(node);
  requestAnimationFrame(() => node.classList.add('is-visible'));
  const remove = () => {
    node.classList.remove('is-visible');
    setTimeout(() => node.remove(), 220);
  };
  node.addEventListener('click', remove);
  if (timeout > 0) setTimeout(remove, timeout);
  return remove;
}
