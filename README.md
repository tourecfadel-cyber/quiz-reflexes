# Réflexe anti-arnaque

Quiz hebdomadaire des agents sur la prise en charge des clients victimes d'arnaques.

- `index.html` : le quiz de l'agent (code personnel, 45 secondes par situation, correction immédiate).
- `admin.html` : l'espace responsable (tableau de bord, agents et codes, QR code, export Excel).
- `base/` : structure de la base Supabase et fonctions serveur.

Les questions, les bonnes réponses et les résultats ne sont pas dans ce dépôt. Ils restent dans la base,
derrière des fonctions serveur : le navigateur ne reçoit jamais une bonne réponse avant que l'agent ait répondu.
