/**
 * This file has been claimed for ownership from @keycloakify/keycloak-admin-ui version 260700.0.3.
 * To relinquish ownership and restore this file to its original content, run the following command:
 * 
 * $ npx keycloakify own --path "admin/colorScheme.ts" --revert
 */

/* IMPORTANT NOTE:
 * If you modify how the light/dark mode is implemented
 * you must also update public/admin/early-color-scheme.js
 * This scrip is ran before this to avoid white flashes
 */

const DARK_THEME_CLASS = "pf-v5-theme-dark";

// Homelab: the admin console is always dark, matching the login theme.
// Keep in sync with public/keycloak-theme/admin/early-color-scheme.js
export function startColorSchemeManagement() {
    document.getElementById("root-color-scheme-style")?.remove();

    const element = document.createElement("style");
    element.id = "root-color-scheme-style";
    element.innerHTML = ":root { color-scheme: dark; }";
    document.head.appendChild(element);

    document.documentElement.style.removeProperty("background-color");
    document.documentElement.classList.add(DARK_THEME_CLASS);
}
