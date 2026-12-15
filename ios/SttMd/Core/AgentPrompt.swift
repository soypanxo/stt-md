/// What "Copiar prompt" puts on the clipboard: setting up a repository is
/// for people who know git, and their agent can walk them through it.
/// Nothing secret goes in it; the token is pasted on the phone by hand.
enum AgentPrompt {
    static let github = """
    Quiero que mis notas de reunión de stt-md (app de iPhone que graba, transcribe y resume reuniones) se guarden en un repositorio de GitHub. Ayúdame paso a paso:

    1. Crea o elige un repositorio privado para las notas. Puede ser mi vault de Markdown si ya lo tengo en GitHub.
    2. Guíame para crear un fine-grained personal access token con acceso SOLO a ese repositorio y el permiso "Contents: Read and write". Ningún otro permiso.
    3. Propón la carpeta de reuniones. stt-md acepta {year}, {month}, {week} (semana ISO) y {date}, por ejemplo: reuniones/{year}/{month}
    4. Si el repositorio es un vault con áreas (carpetas como areas/trabajo), dime cuál es la carpeta de áreas. Si no, déjala vacía.
    5. Si en el Mac uso stt-md con este mismo vault, explícame cómo dejarlo apuntando al clon local del repositorio, para que publique las etiquetas del vault y enlace las reuniones del iPhone en la nota diaria.

    Al final dame exactamente lo que debo escribir en stt-md → Ajustes → Repositorio git: "Repositorio del vault" (usuario/repositorio), "Carpeta de reuniones", "Carpeta de áreas" y "Rama" (vacía si es la principal).
    El token lo pego yo en el teléfono: no lo escribas en ningún archivo ni me pidas que te lo muestre.
    """
}
