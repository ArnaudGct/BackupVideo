const property = 'Version de sauvegarde demandée';
const database = process.env.PORTAL_NOTION_PROJECTS;
const token = process.env.PORTAL_NOTION_READ_TOKEN;
const datePattern = /^V([1-5])\|(\d{13})$/;
const uuid = /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i;

async function main() {
  if (!token || !uuid.test(database)) throw Error('Connexion Notion indisponible');
  const jobs = [];
  let cursor;
  do {
    const response = await fetch(`https://api.notion.com/v1/data_sources/${database}/query`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(12000),
      headers: { Authorization: `Bearer ${token}`, 'Notion-Version': '2025-09-03', 'Content-Type': 'application/json' },
      body: JSON.stringify({ page_size: 100, start_cursor: cursor,
        filter: { property, rich_text: { contains: '|' } } }),
    });
    if (!response.ok) throw Error(`Notion HTTP ${response.status}`);
    const page = await response.json();
    if (!Array.isArray(page.results) || (page.has_more && (!page.next_cursor || page.next_cursor === cursor))) {
      throw Error('Réponse Notion invalide');
    }
    for (const project of page.results) {
      if (project.parent?.data_source_id !== database || project.in_trash || project.archived || !uuid.test(project.id)) continue;
      const fields = project.properties;
      const text = fields[property]?.rich_text?.map(segment => segment.plain_text).join('');
      const keys = datePattern.exec(text);
      const client = fields.Client;
      const title = Object.values(fields).find(value => value.type === 'title')?.title?.map(segment => segment.plain_text).join('');
      if (!keys || !title || client?.has_more || client?.relation?.length !== 1 || !uuid.test(client.relation[0].id)) continue;
      jobs.push({ id: project.id, title, client: client.relation[0].id, version: `V${keys[1]}`, at: Number(keys[2]) });
    }
    cursor = page.has_more ? page.next_cursor : undefined;
  } while (cursor);
  console.log(JSON.stringify(jobs));
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
