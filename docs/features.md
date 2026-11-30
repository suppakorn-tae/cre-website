# Features

What CRE does for the people who use it. This is the product view; the exact scope is in the [requirements](specs/requirements/cre-requirements-usecase.pdf), and the screens are in the [hi-fi UI](specs/ux-ui/CRE-hifi-ui.drawio).

## Start here

| I want to                        | Go to                                     |
| -------------------------------- | ----------------------------------------- |
| See the path a user takes        | [The user journey](#the-user-journey)     |
| See what an assessor can do      | [For assessors](#for-assessors)           |
| See what an administrator can do | [For administrators](#for-administrators) |
| See what holds for every screen  | [Built in](#built-in)                     |
| Look up a term                   | [Glossary](glossary.md)                   |

## The user journey

Answer 55 indicators, then get scores, risk levels, expert advice, a risk plan and a PDF report.

```mermaid
flowchart LR
    A["Sign up or log in<br/>e-mail OTP or Google"] --> B["Dashboard"]
    B --> C["1. Project"]
    C --> D["2. Assessment<br/>autosave"]
    D --> F{"Submit"}
    F --> G["3. Results<br/>overview, table, heat map, H/VH"]
    G --> H["4. Risk plan<br/>advice and strategy"]
    H --> I["5. PDF report"]
    C --> J["New version<br/>older one becomes read-only"]
    J --> K["Compare versions"]
```

How the score behind step 3 is made: [architecture.md](architecture.md#from-answers-to-stored-results). The words: [glossary.md](glossary.md#scores-and-levels).

## For assessors

| Feature               | What you get                                                                                                                                           |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Accounts              | Sign up with e-mail and a one-time code, or with Google. Reset your password or delete your account yourself                                           |
| Projects and versions | Island, type, value, dates and progress for each project. Each new version starts blank; older versions become read-only                               |
| Assessment            | 55 indicators in 3 dimensions and 11 factors, with unit pickers (baht or %, days or %), a question shown on focus, autosave and server-side validation |
| Results               | Scores stored when you submit, never recalculated: an overview, a detail table, a heat map and an H/VH summary                                         |
| Risk plan             | Expert advice for every H and VH indicator, and a strategy for each: reduce, transfer, avoid or accept                                                 |
| PDF report            | Built in the background. It downloads by itself when ready, with a letterhead and running headers                                                      |
| Dashboard and compare | KPI cards, level distribution, H/VH per project, and version-to-version trends and RM per indicator                                                    |

## For administrators

| Feature         | What you get                                                                                                                                   |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| Users           | Search, change roles, deactivate and delete (anonymise). Admins see project and version counts only, never another user's data                 |
| Thresholds      | RL thresholds (a to e) per indicator, and the shared RI<sub>C</sub> and RI<sub>T</sub> tables side by side. Changes apply to new versions only |
| Advice          | One to five advice items per list (RL, RI<sub>C</sub>, RI<sub>T</sub>, RI<sub>E</sub>) for each indicator                                      |
| Research export | Pseudonymised ZIP (no e-mails), built in the background. It expires after 7 days                                                               |
| Audit log       | Every admin action with old and new values, written in the same transaction and append-only in the database                                    |

## Built in

| Quality                  | What it means                                                                                                                                  |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| Accessible               | WCAG 2.2 AA, checked by axe on every page in CI, plus a keyboard and colour-contrast audit. See the [standards table](../README.md#-standards) |
| Light and dark themes    | Follows the system theme or your choice, and contrast is checked for both                                                                      |
| Responsive               | From 320 px phones to desktop. Tables turn into cards on small screens                                                                         |
| Ready for more languages | Every string comes from a message catalogue, and dates use the Buddhist era in Thai. Thai is the only language served today                    |
