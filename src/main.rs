use std::fs;

use anyhow::Result;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{Serializer, ser::PrettyFormatter};

const API_BASE: &str = "https://pokeapi.co/api/v2/";
const POKEMON_SPECIES: &str = "pokemon-species/";
const ENGLISH: &str = "en";

#[derive(Deserialize)]
pub struct Form {
    form_names: Vec<NameEntry>,
    names: Vec<NameEntry>,
    is_default: bool,
    form_name: String,
}

#[derive(Deserialize)]
pub struct Pokemon {
    id: u32,
    forms: Vec<NamedResource>,
}

#[derive(Deserialize)]
pub struct Species {
    varieties: Vec<SpeciesVariety>,
    names: Vec<NameEntry>,
}

#[derive(Deserialize)]
pub struct SpeciesVariety {
    pokemon: NamedResource,
}

#[derive(Deserialize)]
pub struct Index {
    next: Option<String>,
    results: Vec<NamedResource>,
}

#[derive(Deserialize)]
pub struct NamedResource {
    name: String,
    url: String,
}

#[derive(Deserialize)]
pub struct NameEntry {
    language: NamedResource,
    name: String,
}

fn find_name<'a>(names: &'a [NameEntry], language: &str) -> Option<&'a str> {
    for lang in names {
        if lang.language.name == language {
            return Some(&lang.name);
        }
    }

    return None;
}

#[tokio::main]
async fn main() -> Result<()> {
    let client = Client::builder().build()?;

    let mut url = format!("{API_BASE}{POKEMON_SPECIES}");

    let mut out = Vec::new();

    loop {
        println!("{url}");
        let response = client.get(&url).send().await?;
        let index = response.json::<Index>().await?;

        for result in &index.results {
            println!("{}", result.url);
            let response = client.get(&result.url).send().await?;
            let species = response.json::<Species>().await?;

            for variety in &species.varieties {
                println!("{}", variety.pokemon.url);
                let response = client.get(&variety.pokemon.url).send().await?;
                let pokemon = response.json::<Pokemon>().await?;

                for form in &pokemon.forms {
                    let response = client.get(&form.url).send().await?;
                    let form = response.json::<Form>().await?;

                    let name = find_name(&form.names, ENGLISH)
                        .map(str::to_string)
                        .unwrap_or_else(|| {
                            let species_name = find_name(&species.names, ENGLISH).unwrap();
                            let form_name = find_name(&form.form_names, ENGLISH);

                            if let Some(name) = form_name {
                                format!("{species_name} {name}")
                            } else {
                                species_name.to_string()
                            }
                        });
                    let form_name =
                        (pokemon.forms.len() != 1 && !form.is_default).then_some(form.form_name);

                    let entry = if let Some(ref form) = form_name {
                        format!("{name} ({}-{form})", pokemon.id)
                    } else {
                        format!("{name} ({})", pokemon.id)
                    };

                    // skip Spewpa/Scatterbug forms, they don't have sprites in PokeAPI
                    if (pokemon.id == 665 || pokemon.id == 664) && form_name.is_some() {
                        continue;
                    }

                    out.push(entry);
                }
            }
        }

        if let Some(next) = index.next {
            url = next;
        } else {
            break;
        }
    }

    let mut json = Vec::new();
    let formatter = PrettyFormatter::with_indent(b"    ");
    let mut serializer = Serializer::with_formatter(&mut json, formatter);
    out.serialize(&mut serializer)?;

    fs::write("out.json", json)?;

    Ok(())
}
