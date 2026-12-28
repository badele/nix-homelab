#!/usr/bin/env python3

import json
import os
import subprocess
import sys


def select_nixos_attributes(
    config_path="nixosConfigurations.constellation.config.homelab.features",
):
    """
    Execute clan select command and return the JSON output.

    Args:
        config_path: The NixOS configuration path to query

    Returns:
        dict: Parsed JSON data from the command output
    """
    try:
        result = subprocess.run(
            ["clan", "select", config_path], capture_output=True, text=True, check=True
        )
        return json.loads(result.stdout)
    except subprocess.CalledProcessError as e:
        print(f"Error executing command: {e.stderr}", file=sys.stderr)
        raise
    except json.JSONDecodeError as e:
        print(f"Error parsing JSON: {e}", file=sys.stderr)
        raise


def select_catalog():
    """
    Non-NixOS components (Proxmox, OpenTofu, Flux…) declared in catalog/,
    exposed by the flake output homelabCatalog. Same shape as
    homelab.features: { name: { enable, appInfos } }.
    """
    result = subprocess.run(
        ["nix", "eval", "--json", ".#homelabCatalog"],
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(result.stdout)


# HelmRelease annotations read for the documentation
ANNOTATION_PREFIX = "homelab/"

# Key of a NixOS recipe migrated to k3s (appInfos.migratedTo), the k3s app
# keeping the plain key
LEGACY_SUFFIX = "-nixos"


def first_image_tag(values):
    """First image.tag found in Helm values (depth first), or None."""
    if isinstance(values, dict):
        image = values.get("image")
        if isinstance(image, dict) and image.get("tag"):
            return str(image["tag"])
        children = values.values()
    elif isinstance(values, list):
        children = values
    else:
        return None
    for child in children:
        tag = first_image_tag(child)
        if tag:
            return tag
    return None


def select_helmreleases(root="kubernetes"):
    """
    Kubernetes applications deployed by Flux: one entry per HelmRelease that
    has a homelab/description annotation. The version is the application one,
    as Renovate updates it: the first image tag found in spec.values (generic
    charts like bjw-s app-template), otherwise the chart version
    (spec.chart.spec.version).

    Annotations: homelab/description (required), homelab/category,
    homelab/icon, homelab/url, homelab/display-name, homelab/deprecated.
    """
    if not os.path.isdir(root):
        return {}

    import yaml  # only needed when there are Kubernetes manifests

    apps = {}
    for dirpath, _, filenames in os.walk(root):
        for filename in sorted(filenames):
            if not filename.endswith((".yaml", ".yml")):
                continue
            path = os.path.join(dirpath, filename)
            with open(path, encoding="utf-8") as f:
                try:
                    documents = list(yaml.safe_load_all(f))
                except yaml.YAMLError as e:
                    print(f"warning: {path}: {e}", file=sys.stderr)
                    continue
            for doc in documents:
                if not isinstance(doc, dict) or doc.get("kind") != "HelmRelease":
                    continue
                metadata = doc.get("metadata", {})
                annotations = metadata.get("annotations", {}) or {}
                description = annotations.get(f"{ANNOTATION_PREFIX}description")
                if not description:
                    continue
                name = metadata.get("name")
                spec = doc.get("spec", {}) or {}
                chart = (spec.get("chart", {}) or {}).get("spec", {})
                version = first_image_tag(spec.get("values")) or chart.get("version", "")
                apps[name] = {
                    "enable": True,
                    "appInfos": {
                        "category": annotations.get(f"{ANNOTATION_PREFIX}category"),
                        "displayName": annotations.get(
                            f"{ANNOTATION_PREFIX}display-name", name
                        ),
                        "description": description,
                        "icon": annotations.get(f"{ANNOTATION_PREFIX}icon", name),
                        "url": annotations.get(f"{ANNOTATION_PREFIX}url"),
                        "platform": "k8s",
                        "pinnedVersion": version,
                        "deprecated": annotations.get(
                            f"{ANNOTATION_PREFIX}deprecated", ""
                        ),
                        "source": os.path.dirname(path),
                    },
                }
    return apps


def getIconUrl(icon_name):
    """
    Construct the full URL for an icon.
    - default icon, ex: https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/plex.png
    - prefixed mdi-XXXX, ex: https://cdn.jsdelivr.net/gh/Templarian/MaterialDesign/svg/abacus.svg
    - prefixed si-xxx, ex: https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/1password.svg
    - prefixed sh-xxx, ex: https://cdn.jsdelivr.net/gh/selfhst/icons@master/webp/1password.webp
    - beginning with http(s)://, use as is

    Args:
        icon_name: Name of the icon
    Returns:
        str: Full URL to the icon image
    """
    if not icon_name:
        return ""

    # If already a full URL, use as is
    if icon_name.startswith("http://") or icon_name.startswith("https://"):
        return icon_name

    # Material Design Icons (mdi- prefix)
    if icon_name.startswith("mdi-"):
        name = icon_name[4:]  # Remove "mdi-" prefix
        return f"https://cdn.jsdelivr.net/gh/Templarian/MaterialDesign/svg/{name}.svg"

    # Simple Icons (si- prefix)
    if icon_name.startswith("si-"):
        name = icon_name[3:]  # Remove "si-" prefix
        return f"https://cdn.jsdelivr.net/gh/simple-icons/simple-icons/icons/{name}.svg"

    # Selfhost Icons (sh- prefix)
    if icon_name.startswith("sh-"):
        name = icon_name[3:]  # Remove "sh-" prefix
        return f"https://cdn.jsdelivr.net/gh/selfhst/icons/webp/{name}.webp"

    # Default: Homarr dashboard icons
    return (
        f"https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/{icon_name}.png"
    )


def generate_all_available_icons_features_table(
    apps_data,
    columns=6,
    icon_size=48,
):
    """
    Generate an HTML table with app icons linking to all-features.md.

    Args:
        apps_data: Dict of applications with appInfos structure
        columns: Number of columns in the table (default: 6)
        icon_size: Size of icons in pixels (default: 48)

    Returns:
        str: HTML table markup
    """
    # Extract enabled apps from the data structure
    apps = []
    for app_key, app_data in apps_data.items():
        app_infos = app_data.get("appInfos", {})

        # Legacy NixOS recipe: the app that replaces it is in the grid
        if app_infos.get("migratedTo"):
            continue

        # Build icon URL
        icon_name = app_infos.get("icon", "")
        icon_url = getIconUrl(icon_name)

        # Check if app is deprecated
        deprecated_msg = app_infos.get("deprecated", "")

        # Get category and create anchor slug
        category = app_infos.get("category", "")

        # If deprecated, link to deprecated-services section, otherwise to category
        if deprecated_msg:
            doc_url = "/docs/all-features.md#deprecated-services"
        else:
            category_slug = (
                category.lower().replace(" ", "-") if category else "uncategorized"
            )
            doc_url = f"/docs/all-features.md#{category_slug}"

        apps.append(
            {
                "key": app_key,
                "name": app_infos.get("displayName", app_key),
                "icon": icon_url,
                "icon_name": icon_name,  # Keep original icon name
                "url": doc_url,
                "description": app_infos.get("description", ""),
                "category": app_infos.get("category", ""),
                "deprecated": deprecated_msg,
            }
        )

    if not apps:
        return "<p>No enabled applications found.</p>"

    # Sort apps alphabetically by name
    apps = sorted(apps, key=lambda x: x["name"].lower())

    html = ['<table align="center">']

    # Process apps in chunks of 'columns'
    for i in range(0, len(apps), columns):
        chunk = apps[i : i + columns]

        # Start row
        html.append("  <tr>")

        # Add cells for this row
        for app in chunk:
            icon_url = app["icon"]
            icon_name = app["icon_name"]
            name = app["name"]
            url = app["url"]
            description = app["description"]

            html.append(f'    <td align="center" width="{100 // columns}%">')

            # If we have an icon URL, use it, otherwise show icon name as text
            if icon_url:
                if url:
                    html.append(f'      <a href="{url}" title="{description}">')
                html.append(
                    f'        <img src="{icon_url}" width="{icon_size}" height="{icon_size}" alt="{name}"/>'
                )
                html.append(f"        <br/>{name}")
                if url:
                    html.append(f"      </a>")
            else:
                # Fallback: show icon name and app name
                if url:
                    html.append(f'      <a href="{url}" title="{description}">')
                html.append(f"        {icon_name or '📦'}<br/>{name}")
                if url:
                    html.append(f"      </a>")

            html.append("    </td>")

        # Fill remaining cells if row is incomplete
        remaining = columns - len(chunk)
        for _ in range(remaining):
            html.append(f'    <td width="{100 // columns}%"></td>')

        # End row
        html.append("  </tr>")

    html.append("</table>")

    return "\n".join(html)


def create_category_slug(category):
    """
    Create a URL-safe slug from a category name.

    Args:
        category: Category name

    Returns:
        str: URL-safe slug
    """
    if not category:
        return "uncategorized"
    return category.lower().replace(" ", "-").replace("_", "-")


def extract_apps_from_data(apps_data, only_enabled=True, include_deprecated=True):
    """
    Extract and transform app data from the raw JSON structure.

    Args:
        apps_data: Dict of applications with appInfos structure
        only_enabled: Only include enabled apps (default: True)
        include_deprecated: Include deprecated apps (default: True)

    Returns:
        list: List of app dictionaries with normalized structure (sorted alphabetically by name)
    """
    apps = []
    for app_key, app_data in apps_data.items():
        # Skip disabled apps if requested
        if only_enabled and not app_data.get("enable", False):
            continue

        app_infos = app_data.get("appInfos", {})

        # Skip deprecated apps if requested
        deprecated_msg = app_infos.get("deprecated", "")
        if not include_deprecated and deprecated_msg:
            continue

        # Extract and normalize data
        icon_name = app_infos.get("icon", "")
        icon_url = getIconUrl(icon_name)
        category = app_infos.get("category", "")

        apps.append(
            {
                "key": app_key,
                "name": app_infos.get("displayName", app_key),
                "icon_url": icon_url,
                "icon_name": icon_name,
                "category": category,
                "category_slug": create_category_slug(category),
                "platform": app_infos.get("platform", ""),
                "version": app_infos.get("pinnedVersion", ""),
                "description": app_infos.get("description", ""),
                "url": app_infos.get("url", ""),
                "service_url": app_infos.get("serviceURL", ""),
                "source": app_infos.get("source")
                or f"modules/nixos/features/{app_key.removesuffix(LEGACY_SUFFIX)}",
                "deprecated": deprecated_msg,
                "migrated_to": app_infos.get("migratedTo") or "",
                "enabled": app_data.get("enable", False),
            }
        )

    # Sort apps alphabetically by name
    return sorted(apps, key=lambda x: x["name"].lower())


def generate_features_table_by_category(apps, icon_size=32):
    """
    Generate HTML table grouped by category with app details.
    Apps are sorted alphabetically within each category.

    Args:
        apps: List of app dictionaries
        icon_size: Size of icons in pixels (default: 32)

    Returns:
        str: HTML table markup
    """
    if not apps:
        return "<p>No applications found.</p>"

    # Group apps by category
    apps_by_category = {}
    for app in apps:
        category = app["category"] or "Uncategorized"
        if category not in apps_by_category:
            apps_by_category[category] = []
        apps_by_category[category].append(app)

    # Sort categories alphabetically
    sorted_categories = sorted(apps_by_category.keys())

    html = []

    for category in sorted_categories:
        # Sort apps within category alphabetically by name (case-insensitive)
        category_apps = sorted(
            apps_by_category[category], key=lambda x: x["name"].lower()
        )
        category_slug = create_category_slug(category)

        # Category header
        html.append(f'<h2 id="{category_slug}">{category}</h2>')
        html.append("<table>")
        html.append("  <thead>")
        html.append("    <tr>")
        html.append("      <th>Icon</th>")
        html.append("      <th>Service Name</th>")
        html.append("      <th>Platform</th>")
        html.append("      <th>Version</th>")
        html.append("      <th>Description</th>")
        html.append("    </tr>")
        html.append("  </thead>")
        html.append("  <tbody>")

        for app in category_apps:
            html.append("    <tr>")

            # Icon column
            html.append('      <td align="center">')
            if app["icon_url"]:
                html.append(
                    f'        <img src="{app["icon_url"]}" width="{icon_size}" height="{icon_size}" alt="{app["name"]}"/>'
                )
            else:
                html.append(f"        {app['icon_name'] or '📦'}")
            html.append("      </td>")

            # Service Name column
            html.append("      <td>")

            # Check if local documentation exists
            local_doc_file = f"docs/features/{app['key']}.md"

            if os.path.exists(local_doc_file):
                # Use local markdown file
                html.append(f'        <a href="/{local_doc_file}">{app["name"]} 📚</a>')
            elif app["url"]:
                # Fall back to remote URL
                html.append(f'        <a href="{app["url"]}">{app["name"]}</a>')
            else:
                # No link available
                html.append(f"        {app['name']}")
            html.append("      </td>")

            # Platform column
            html.append(f"      <td>{app['platform']}</td>")

            # Version column
            html.append(f"      <td>{app['version']}</td>")

            # Description column
            html.append(f"      <td>{app['description']}</td>")

            html.append("    </tr>")

        html.append("  </tbody>")
        html.append("</table>")
        html.append("")  # Empty line between categories

    return "\n".join(html)


def generate_deprecated_table(apps, icon_size=32):
    """
    Generate HTML table for deprecated applications.
    Apps are sorted alphabetically by name.

    Columns:
      - Icon
      - Service Name
      - Category
      - Platform
      - Version
      - Description
      - Deprecation Notice

    Args:
        apps: List of app dictionaries (should only contain deprecated apps)
        icon_size: Size of icons in pixels (default: 32)

    Returns:
        str: HTML table markup
    """
    deprecated_apps = [app for app in apps if app["deprecated"]]

    if not deprecated_apps:
        return ""

    # Sort alphabetically by name (case-insensitive)
    deprecated_apps = sorted(deprecated_apps, key=lambda x: x["name"].lower())

    html = []
    html.append('<h2 id="deprecated-services">Deprecated Services</h2>')
    html.append("<table>")
    html.append("  <thead>")
    html.append("    <tr>")
    html.append("      <th>Icon</th>")
    html.append("      <th>Service Name</th>")
    html.append("      <th>Category</th>")
    html.append("      <th>Platform</th>")
    html.append("      <th>Version</th>")
    html.append("      <th>Description</th>")
    html.append("      <th>Deprecation Notice</th>")
    html.append("    </tr>")
    html.append("  </thead>")
    html.append("  <tbody>")

    for app in deprecated_apps:
        html.append("    <tr>")

        # Icon column
        html.append('      <td align="center">')
        if app["icon_url"]:
            html.append(
                f'        <img src="{app["icon_url"]}" width="{icon_size}" height="{icon_size}" alt="{app["name"]}"/>'
            )
        else:
            html.append(f"        {app['icon_name'] or '📦'}")
        html.append("      </td>")

        # Service Name column
        html.append("      <td>")

        # Check if local documentation exists
        local_doc_file = f"docs/features/{app['key']}.md"

        if os.path.exists(local_doc_file):
            # Use local markdown file
            html.append(f'        <a href="/{local_doc_file}">{app["name"]} 📚</a>')
        elif app["url"]:
            # Fall back to remote URL
            html.append(f'        <a href="{app["url"]}">{app["name"]}</a>')
        else:
            # No link available
            html.append(f"        {app['name']}")
        html.append("      </td>")

        # Category column
        html.append(f"      <td>{app['category']}</td>")

        # Platform column
        html.append(f"      <td>{app['platform']}</td>")

        # Version column
        html.append(f"      <td>{app['version']}</td>")

        # Description column
        html.append(f"      <td>{app['description']}</td>")

        # Deprecated message column
        html.append(f"      <td><em>{app['deprecated']}</em></td>")

        html.append("    </tr>")

    html.append("  </tbody>")
    html.append("</table>")

    return "\n".join(html)


def generate_legacy_table(apps, replacements, icon_size=32):
    """
    Generate HTML table for the legacy NixOS recipes: NixOS (podman) features
    replaced by an app of the k3s cluster (appInfos.migratedTo), kept as a
    fallback. Apps are sorted alphabetically by name.

    Columns: Icon, Service Name, From (platform and version of the recipe),
    To (platform and version of the app that replaces it), Migrated to, Source

    replacements: key → app that replaces the recipe (same key, without suffix)
    """
    legacy_apps = sorted(
        (app for app in apps if app["migrated_to"]), key=lambda x: x["name"].lower()
    )
    if not legacy_apps:
        return ""

    html = []
    html.append('<h2 id="legacy-nixos-recipes">Legacy NixOS recipes</h2>')
    html.append(
        "<p>NixOS recipes replaced by an app of the k3s cluster (Flux), kept for now as a fallback "
        '(<a href="/docs/FLUX.md#migrating-a-nixos-recipe">Migrating a NixOS recipe</a>).</p>'
    )
    html.append("<table>")
    html.append("  <thead>")
    html.append("    <tr>")
    for column in ("Icon", "Service Name", "From", "To", "Migrated to", "Source"):
        html.append(f"      <th>{column}</th>")
    html.append("    </tr>")
    html.append("  </thead>")
    html.append("  <tbody>")

    for app in legacy_apps:
        key = app["key"].removesuffix(LEGACY_SUFFIX)
        html.append("    <tr>")
        html.append('      <td align="center">')
        if app["icon_url"]:
            html.append(
                f'        <img src="{app["icon_url"]}" width="{icon_size}" height="{icon_size}" alt="{app["name"]}"/>'
            )
        else:
            html.append(f"        {app['icon_name'] or '📦'}")
        html.append("      </td>")
        local_doc_file = f"docs/features/{key}.md"
        if os.path.exists(local_doc_file):
            html.append(
                f'      <td><a href="/{local_doc_file}#legacy-nixos-recipe">{app["name"]} 📚</a></td>'
            )
        else:
            html.append(f"      <td>{app['name']}</td>")
        target = replacements.get(key, {})
        platform = target.get("platform", "")
        html.append(f"      <td>{app['platform']}({app['version']})</td>")
        html.append(
            f"      <td>{'k3s' if platform == 'k8s' else platform}({target.get('version', '')})</td>"
        )
        html.append(
            f'      <td><a href="/{app["migrated_to"]}">{app["migrated_to"]}</a></td>'
        )
        html.append(f'      <td><a href="/{app["source"]}">{app["source"]}</a></td>')
        html.append("    </tr>")

    html.append("  </tbody>")
    html.append("</table>")

    return "\n".join(html)


def generate_all_available_features_table(apps_data, icon_size=32):
    """
    Generate an HTML tables with all features (by category section), sorted by application name

    Active services table columns:
      - Icon
      - Service Name
      - Platform
      - Version
      - Description

    Deprecated services table columns:
      - Icon
      - Service Name
      - Platform
      - Version
      - Description
      - Deprecated message

    Args:
        apps_data: Dict of applications with appInfos structure
        icon_size: Size of icons in pixels (default: 32)

    Returns:
        str: Complete HTML markup with all tables
    """
    # Extract all apps (enabled and disabled, deprecated and active)
    all_apps = extract_apps_from_data(
        apps_data, only_enabled=False, include_deprecated=True
    )

    # Separate active, legacy (migrated to k3s) and deprecated apps
    active_apps = [
        app for app in all_apps if not app["deprecated"] and not app["migrated_to"]
    ]
    legacy_apps = [app for app in all_apps if app["migrated_to"]]
    deprecated_apps = [
        app for app in all_apps if app["deprecated"] and not app["migrated_to"]
    ]

    html_parts = []

    # Generate active apps table by category
    if active_apps:
        html_parts.append(generate_features_table_by_category(active_apps, icon_size))

    # Generate legacy NixOS recipes table
    if legacy_apps:
        if html_parts:
            html_parts.append("\n---\n")
        by_key = {app["key"]: app for app in all_apps}
        html_parts.append(generate_legacy_table(legacy_apps, by_key, icon_size))

    # Generate deprecated apps table
    if deprecated_apps:
        if html_parts:
            html_parts.append("\n---\n")
        html_parts.append(generate_deprecated_table(deprecated_apps, icon_size))

    return "\n".join(html_parts)


def generate_feature_detail_html(app, icon_size=64, legacy=None):
    """
    Generate detailed HTML description for a single feature/app.

    Args:
        app: App dictionary with normalized structure
        icon_size: Size of icon in pixels (default: 64)
        legacy: the legacy NixOS recipe this app replaces, if any

    Returns:
        str: HTML markup with detailed app information
    """
    html = []

    # Header with icon and name
    html.append('<div class="feature-detail">')
    html.append(f'  <h1 id="{app["key"]}">')
    if app["icon_url"]:
        html.append(
            f'    <img src="{app["icon_url"]}" width="{icon_size}" height="{icon_size}" alt="{app["name"]}" style="vertical-align: middle; margin-right: 10px;"/>'
        )
    html.append(f"    {app['name']}")
    html.append("  </h1>")

    # Basic information table
    html.append("  <h2>Basic Information</h2>")

    if app["description"]:
        html.append(f"  <p>{app['description']}</p>")

    html.append("  <table>")
    html.append("    <tbody>")

    # Add table rows for each piece of information
    html.append("      <tr>")
    html.append("        <th>Category</th>")
    html.append("        <td>")
    if app["category"]:
        category_anchor = app["category_slug"]
        html.append(
            f'<a href="/docs/all-features.md#{category_anchor}">{app["category"]}</a>'
        )
    else:
        html.append("Uncategorized")
    html.append("        </td>")
    html.append("      </tr>")

    # Other info items
    info_items = [
        ("Platform", app["platform"]),
        ("Version", app["version"]),
        (
            "Site link",
            f'<a href="{app["url"]}">{app["url"]}</a>' if app["url"] else " - ",
        ),
        (
            "Source",
            f'<a href="../../{app["source"]}">{app["source"]}</a>',
        ),
    ]

    for label, value in info_items:
        if value:
            html.append("      <tr>")
            html.append(f"        <th>{label}</th>")
            html.append(f"        <td>{value}</td>")
            html.append("      </tr>")

    html.append("    </tbody>")
    html.append("  </table>")

    # Legacy NixOS recipe replaced by this app
    if legacy:
        html.append('  <h2 id="legacy-nixos-recipe">Legacy NixOS recipe</h2>')
        html.append(
            "  <p>This app replaces a NixOS recipe, kept for now as a fallback "
            '(<a href="/docs/FLUX.md#migrating-a-nixos-recipe">Migrating a NixOS recipe</a>).</p>'
        )
        html.append("  <table>")
        html.append("    <tbody>")
        for label, value in (
            ("Platform", legacy["platform"]),
            ("Version", legacy["version"]),
            ("Source", f'<a href="../../{legacy["source"]}">{legacy["source"]}</a>'),
        ):
            html.append("      <tr>")
            html.append(f"        <th>{label}</th>")
            html.append(f"        <td>{value}</td>")
            html.append("      </tr>")
        html.append("    </tbody>")
        html.append("  </table>")

    # Deprecation notice if applicable
    if app["deprecated"]:
        html.append("  <h2>⚠️ Deprecation Notice</h2>")
        html.append(f'  <div class="deprecation-notice">')
        html.append(f"    <p><em>{app['deprecated']}</em></p>")
        html.append("  </div>")

    html.append("</div>")

    return "\n".join(html)


def generate_all_feature_detail_files(apps_data, icon_size=64):
    """
    Generate detailed HTML files for all features/apps.
    Files are generated in alphabetical order by app name.

    Args:
        apps_data: Dict of applications with appInfos structure
        icon_size: Size of icons in pixels (default: 64)

    Returns:
        int: Number of files generated
    """
    # Extract all apps (enabled and disabled) - already sorted by extract_apps_from_data
    all_apps = extract_apps_from_data(
        apps_data, only_enabled=False, include_deprecated=True
    )

    by_key = {app["key"]: app for app in all_apps}
    count = 0
    for app in all_apps:
        if app["migrated_to"]:
            continue  # shown on the page of the app that replaces it
        legacy = by_key.get(f"{app['key']}{LEGACY_SUFFIX}")
        content = generate_feature_detail_html(app, icon_size, legacy)
        filename = f"feature_{app['key']}.html"
        writeContentToFile(filename, content)
        count += 1

    return count


def writeContentToFile(filename, content):
    """
    Write content to a file.
    Args:
        filename: Name of the file
        content: Content to write
    """

    os.makedirs(".templates", exist_ok=True)
    with open(f".templates/{filename}", "w", encoding="utf-8") as f:
        f.write(content)


if __name__ == "__main__":
    # NixOS features + catalog (Proxmox, OpenTofu, Flux) + Flux HelmReleases
    data = select_nixos_attributes()
    for source in (select_catalog(), select_helmreleases()):
        for key, value in source.items():
            if key in data:
                infos = value["appInfos"]
                platform = infos.get("platform", "other")
                # NixOS recipe migrated to k3s (appInfos.migratedTo): the k3s
                # app takes the name, the recipe becomes a legacy entry
                if data[key]["appInfos"].get("migratedTo") and platform == "k8s":
                    data[f"{key}{LEGACY_SUFFIX}"] = data.pop(key)
                    data[key] = value
                    continue
                # Other duplicates (same app on two platforms, not marked as
                # migrated): keep both, suffixed.
                if f"{key}-{platform}" in data or data[key]["appInfos"].get("platform") == platform:
                    print(f"warning: {key} defined twice, keeping the first one", file=sys.stderr)
                    continue
                infos["displayName"] = f'{infos.get("displayName") or key} ({platform})'
                key = f"{key}-{platform}"
            data[key] = value

    for key, value in data.items():
        migrated_to = value.get("appInfos", {}).get("migratedTo")
        if migrated_to and not key.endswith(LEGACY_SUFFIX):
            print(
                f"warning: {key}: migratedTo {migrated_to}, but no HelmRelease named {key}",
                file=sys.stderr,
            )

    # Generate icon grid table
    content = generate_all_available_icons_features_table(
        data,
        columns=6,
        icon_size=48,
    )
    writeContentToFile("generate_all_available_icons_features_table.html", content)

    # Generate detailed features table
    content = generate_all_available_features_table(data, icon_size=48)
    writeContentToFile("generate_all_available_features_table.html", content)

    # Generate individual feature detail files
    count = generate_all_feature_detail_files(data, icon_size=64)
    print(f"Generated {count} feature detail files in .templates/", file=sys.stderr)
