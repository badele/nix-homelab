<!-- BEGIN SECTION feature_informations file=./.templates/feature_grist.html -->

<div class="feature-detail">
  <h1 id="grist">
    <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/grist.png" width="64" height="64" alt="grist" style="vertical-align: middle; margin-right: 10px;"/>
    grist
  </h1>
  <h2>Basic Information</h2>
  <p>Next generation of spreadsheets</p>
  <table>
    <tbody>
      <tr>
        <th>Category</th>
        <td>
<a href="/docs/all-features.md#essentials">Essentials</a>
        </td>
      </tr>
      <tr>
        <th>Platform</th>
        <td>k8s</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>1.7.23</td>
      </tr>
      <tr>
        <th>Site link</th>
        <td><a href="https://github.com/gristlabs/grist-core">https://github.com/gristlabs/grist-core</a></td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../kubernetes/apps/private/grist/app">kubernetes/apps/private/grist/app</a></td>
      </tr>
    </tbody>
  </table>
  <h2 id="legacy-nixos-recipe">Legacy NixOS recipe</h2>
  <p>This app replaces a NixOS recipe, kept for now as a fallback (<a href="/docs/FLUX.md#migrating-a-nixos-recipe">Migrating a NixOS recipe</a>).</p>
  <table>
    <tbody>
      <tr>
        <th>Platform</th>
        <td>podman</td>
      </tr>
      <tr>
        <th>Version</th>
        <td>1.7.7</td>
      </tr>
      <tr>
        <th>Source</th>
        <td><a href="../../modules/nixos/features/grist">modules/nixos/features/grist</a></td>
      </tr>
    </tbody>
  </table>
</div>

<!-- END SECTION feature_informations -->

## What is Grist?

[Grist](https://www.getgrist.com/) is a modern relational spreadsheet that
combines the flexibility of spreadsheets with the power of databases. It
structures data like a database while maintaining a familiar spreadsheet
interface.

Grist supports Python formulas, custom layouts, forms, and granular access
control, making it ideal for teams needing flexible data management.

![Grist interface](../imgs/grist.png)

## Why Use Grist?

> Spreadsheet with database superpowers

**Key benefits:**

- **Database Structure**: Treats rows as records with relational capabilities
- **Python Formulas**: Full Python syntax support for advanced calculations
- **AI Assistant**: AI-powered formula generation using plain language
- **Custom Layouts**: Drag-and-drop widgets (tables, cards, charts)
- **Forms & Surveys**: Create and share forms with real-time data analysis
- **Access Control**: Granular permissions down to row and column level
- **SQLite Backend**: Portable, self-contained format based on SQLite

## Learn More

- [Grist Official Website](https://www.getgrist.com/)
- [Grist GitHub Repository](https://github.com/gristlabs/grist-core)
- [Grist Documentation](https://www.getgrist.com/product/)
