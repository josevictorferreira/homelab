/**
 * This file has been claimed for ownership from @keycloakify/keycloak-admin-ui version 260700.0.3.
 * To relinquish ownership and restore this file to its original content, run the following command:
 * 
 * $ npx keycloakify own --path "admin/early-color-scheme.js" --public --revert
 * 
 * early-color-scheme.js is a special file that will be imported in the head automatically by Keycloakify.
 * Note that this file is not loaded in Storybook or when using the Vite DEV server.
 * To test it you can use `NO_DEV_SERVER=true npx keycloakify start-keycloak` (NO_DEV_SERVER is only relevant for Account SPA and Admin themes)
 */

// Homelab: the admin console is always rendered in the dark neon theme.
{
    const element = document.createElement("style");

    element.id = "root-color-scheme-style";
    element.innerHTML = ":root { color-scheme: dark; }";

    document.head.appendChild(element);
    document.documentElement.style.backgroundColor = "#08080f";
    document.documentElement.classList.add("pf-v5-theme-dark");
}
