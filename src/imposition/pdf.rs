use lopdf::Document as LoDocument;
use pdfium_render::prelude::Pdfium;
use std::path::Path;

use super::{
    geometry::{source_page_geometry_with_bleed, SourcePageGeometry},
    model::{
        orientation_for, BleedDetection, GangUpPreset, PdfAnalysis, PdfBox, ProductionWarning,
        SizeInches,
    },
};
use crate::{
    adapters::UploadFile,
    documents as pdf_io,
    error::{AppError, AppResult},
    progress::{report, ProgressCallback},
    MAX_SOURCE_PDF_PAGES,
};

const SIZE_TOLERANCE: f64 = 0.01;
const COMMON_BLEEDS: [f64; 3] = [0.0625, 0.125, 0.25];

pub(super) fn page_metadata(
    document: &LoDocument,
    id: lopdf::ObjectId,
    geometry: &SourcePageGeometry,
) -> AppResult<super::model::SourcePage> {
    let page = document.get_dictionary(id).ok();
    Ok(super::model::SourcePage {
        source_pdf_size: geometry.size,
        source_trim_box: geometry.trim_box,
        preview_box: Some(super::geometry::transformed_box(
            geometry.page_box,
            geometry.normalization,
        )?),
        physical_size_assumed: page
            .and_then(|p| p.get(b"PdfToolsAssumedPhysicalSize").ok())
            .and_then(|v| v.as_bool().ok())
            .unwrap_or(false),
        filename: page
            .and_then(|p| p.get(b"PdfToolsSourceFilename").ok())
            .and_then(|v| v.as_str().ok())
            .map(|v| String::from_utf8_lossy(v).into_owned()),
        original_page_number: page
            .and_then(|p| p.get(b"PdfToolsSourcePage").ok())
            .and_then(|v| v.as_i64().ok())
            .and_then(|v| usize::try_from(v).ok()),
    })
}

/// Stage a render-only view with the same full artwork boundary as export.
/// The prepared source remains immutable. The existing renderer keeps its page,
/// pixel, duplicate-page, and cooperative deadline limits.
pub(crate) fn prepare_artwork_preview(
    path: &Path,
    staging_dir: &Path,
    page_numbers: &[usize],
    source_bleed_override: Option<f64>,
    max_bytes: Option<usize>,
) -> AppResult<crate::adapters::StagedImposeUpload> {
    if source_bleed_override
        .is_some_and(|amount| !amount.is_finite() || !(0.001..=1.0).contains(&amount))
    {
        return Err(AppError::bad_request(
            "PDF bleed per side must be from 0.001 to 1 inch.",
        ));
    }
    if page_numbers.is_empty() || page_numbers.len() > 4 {
        return Err(AppError::invalid_request(
            "preview batches require from 1 to 4 pages",
        ));
    }
    let mut seen = std::collections::HashSet::new();
    if page_numbers.iter().any(|n| *n == 0 || !seen.insert(*n)) {
        return Err(AppError::invalid_request(
            "preview pages must be distinct positive page numbers",
        ));
    }
    let mut document = LoDocument::load(path).map_err(|e| {
        AppError::bad_request_cause(crate::documents::unreadable_pdf_message(None), e)
    })?;
    let pages = document.get_pages();
    if pages.is_empty() || pages.len() > MAX_SOURCE_PDF_PAGES {
        return Err(AppError::invalid_request("invalid source page count"));
    }
    for number in page_numbers {
        let key = u32::try_from(*number)
            .map_err(|_| AppError::invalid_request("preview page is out of range"))?;
        let id = *pages
            .get(&key)
            .ok_or_else(|| AppError::invalid_request("preview page is out of range"))?;
        let geometry = source_page_geometry_with_bleed(&document, id, source_bleed_override)?;
        let bounds = geometry
            .page_box
            .into_iter()
            .map(lopdf::Object::from)
            .collect::<Vec<_>>();
        let page = document.get_dictionary_mut(id).map_err(|e| {
            AppError::bad_request_cause(crate::documents::unreadable_pdf_message(None), e)
        })?;
        page.set("MediaBox", bounds.clone());
        page.set("CropBox", bounds);
    }
    let mut bytes = Vec::new();
    document
        .save_to(&mut bytes)
        .map_err(|e| AppError::internal_cause("could not stage artwork preview", e))?;
    crate::adapters::validate_download_size(bytes.len(), max_bytes)?;
    crate::adapters::StagedImposeUpload::from_bytes(
        staging_dir,
        "artwork-preview.pdf".to_string(),
        &bytes,
    )
}
const COMMON_FINISHED_SIZES: [SizeInches; 5] = [
    SizeInches {
        width: 3.5,
        height: 2.0,
    },
    SizeInches {
        width: 4.0,
        height: 6.0,
    },
    SizeInches {
        width: 5.0,
        height: 7.0,
    },
    SizeInches {
        width: 5.5,
        height: 8.5,
    },
    SizeInches {
        width: 8.5,
        height: 11.0,
    },
];

pub(crate) fn analyze_pdf(
    pdfium: &Pdfium,
    file: UploadFile,
    presets: Vec<GangUpPreset>,
    progress: Option<ProgressCallback>,
) -> AppResult<PdfAnalysis> {
    report(&progress, 35, "Reading PDF structure")?;
    let UploadFile { filename, bytes } = file;
    let structural_document = LoDocument::load_mem(&bytes).map_err(|error| {
        AppError::bad_request_cause(crate::documents::lopdf_open_error_message(&error), error)
    })?;
    let renderable_page_count = pdf_io::page_count(
        pdf_io::load_pdf(pdfium, bytes, Some(&filename))?
            .pages()
            .len(),
    )?;
    analyze_loaded(
        filename,
        structural_document,
        Some(renderable_page_count),
        presets,
        progress,
    )
}

pub(crate) fn analyze_pdf_structural(
    file: UploadFile,
    presets: Vec<GangUpPreset>,
    progress: Option<ProgressCallback>,
) -> AppResult<PdfAnalysis> {
    report(&progress, 35, "Reading PDF structure")?;
    let UploadFile { filename, bytes } = file;
    let structural_document = LoDocument::load_mem(&bytes).map_err(|error| {
        AppError::bad_request_cause(crate::documents::lopdf_open_error_message(&error), error)
    })?;
    analyze_loaded(filename, structural_document, None, presets, progress)
}

pub(crate) fn analyze_pdf_path_structural(
    filename: String,
    path: &Path,
    presets: Vec<GangUpPreset>,
    progress: Option<ProgressCallback>,
) -> AppResult<PdfAnalysis> {
    report(&progress, 35, "Reading PDF structure")?;
    let structural_document = LoDocument::load(path).map_err(|error| {
        AppError::bad_request_cause(crate::documents::lopdf_open_error_message(&error), error)
    })?;
    analyze_loaded(filename, structural_document, None, presets, progress)
}

fn analyze_loaded(
    filename: String,
    structural_document: LoDocument,
    renderable_page_count: Option<usize>,
    presets: Vec<GangUpPreset>,
    progress: Option<ProgressCallback>,
) -> AppResult<PdfAnalysis> {
    let page_count = structural_document.get_pages().len();
    if renderable_page_count.is_some_and(|renderable| renderable != page_count) {
        return Err(AppError::bad_request(
            "The artwork could not be read. It may be damaged; export it again and retry.",
        ));
    }
    if page_count == 0 {
        return Err(AppError::bad_request(
            "This artwork has no pages. Add a different file.",
        ));
    }
    if page_count > MAX_SOURCE_PDF_PAGES {
        return Err(AppError::payload_too_large(format!(
            "This artwork has more than {MAX_SOURCE_PDF_PAGES} pages. Use a shorter PDF."
        )));
    }

    report(
        &progress,
        inspection_percent(1, page_count),
        format!("Inspected page 1 of {page_count}"),
    )?;
    let page_ids = structural_document
        .get_pages()
        .into_values()
        .collect::<Vec<_>>();
    if page_ids.len() != page_count {
        return Err(AppError::bad_request(
            "The artwork could not be read. It may be damaged; export it again and retry.",
        ));
    }
    let first_page_id = page_ids
        .first()
        .copied()
        .ok_or_else(|| AppError::bad_request("This artwork has no pages. Add a different file."))?;
    let first_geometry =
        source_page_geometry_with_bleed(&structural_document, first_page_id, None)?;
    let source_pdf_size = first_geometry.size;
    let mut source_pages = vec![page_metadata(
        &structural_document,
        first_page_id,
        &first_geometry,
    )?];
    for page_number in 2..=page_count {
        let page_id = page_ids.get(page_number - 1).copied().ok_or_else(|| {
            AppError::bad_request(
                "The artwork could not be read. It may be damaged; export it again and retry.",
            )
        })?;
        let geometry = source_page_geometry_with_bleed(&structural_document, page_id, None)?;
        source_pages.push(page_metadata(&structural_document, page_id, &geometry)?);
        report(
            &progress,
            inspection_percent(page_number, page_count),
            format!("Inspected page {page_number} of {page_count}"),
        )?;
    }
    let media_box = first_geometry.media_box;
    let crop_box = Some(first_geometry.crop_box);
    let bleed_box = first_geometry.bleed_box;
    let trim_box = first_geometry.trim_box;
    report(&progress, 88, "Detecting trim size and bleed")?;
    let explicit_cut = trim_box.as_ref().or_else(|| {
        crop_box
            .as_ref()
            .filter(|crop| media_box.as_ref().is_some_and(|media| media != *crop))
    });
    let (matched_preset_id, suggested_finished_cut_size, likely_bleed) = if source_pages[0]
        .physical_size_assumed
    {
        (
                None,
                Some(source_pdf_size),
                BleedDetection {
                    detected: false,
                    amount_per_side: 0.0,
                    horizontal: 0.0,
                    vertical: 0.0,
                    notes: vec!["Image physical size is assumed at 300 DPI; bleed requires an explicit cut size.".to_string()],
                },
            )
    } else {
        detect_finished_size_and_bleed(source_pdf_size, explicit_cut, &presets)
    };
    let mut warnings = Vec::new();

    if !likely_bleed.detected {
        warnings.push(ProductionWarning::new(
            "No bleed detected.",
            "Cuts may show white edges.",
            "Scale artwork, or continue only without edge-to-edge color.",
        ));
    }

    Ok(PdfAnalysis {
        source_pages,
        filename,
        page_count,
        source_pdf_size,
        orientation: orientation_for(source_pdf_size),
        media_box,
        crop_box,
        bleed_box,
        trim_box,
        likely_bleed,
        matched_preset_id,
        suggested_finished_cut_size,
        appears_duplex: page_count >= 2,
        orientation_adjusted_pages: 0,
        warnings,
    })
}

fn inspection_percent(completed: usize, total: usize) -> u8 {
    45 + ((completed * 40) / total.max(1)) as u8
}

pub(super) fn detect_finished_size_and_bleed(
    source: SizeInches,
    trim_box: Option<&PdfBox>,
    presets: &[GangUpPreset],
) -> (Option<String>, Option<SizeInches>, BleedDetection) {
    if let Some(trim_box) = trim_box {
        let trim_size = SizeInches {
            width: round4(trim_box.width),
            height: round4(trim_box.height),
        };
        let matched = matching_preset(trim_size, presets);
        // An explicit cut boundary is authoritative even when it fills the
        // artwork. Do not reinterpret a custom TrimBox as a common size plus bleed.
        return (
            matched.map(|preset| preset.id.clone()),
            Some(trim_size),
            bleed_detection(source, trim_size),
        );
    }

    for preset in presets {
        for candidate in [
            preset.finished_cut_size,
            SizeInches {
                width: preset.finished_cut_size.height,
                height: preset.finished_cut_size.width,
            },
        ] {
            if same_size(source, candidate) {
                return (
                    Some(preset.id.clone()),
                    Some(candidate),
                    BleedDetection {
                        detected: false,
                        amount_per_side: 0.0,
                        horizontal: 0.0,
                        vertical: 0.0,
                        notes: vec!["Source PDF matches a known finished size.".to_string()],
                    },
                );
            }
            let bleed = bleed_detection(source, candidate);
            if bleed.detected {
                return (Some(preset.id.clone()), Some(candidate), bleed);
            }
        }
    }

    for finished_size in COMMON_FINISHED_SIZES {
        for candidate in [
            finished_size,
            SizeInches {
                width: finished_size.height,
                height: finished_size.width,
            },
        ] {
            if same_size(source, candidate) {
                return (
                    None,
                    Some(candidate),
                    BleedDetection {
                        detected: false,
                        amount_per_side: 0.0,
                        horizontal: 0.0,
                        vertical: 0.0,
                        notes: vec!["Source PDF matches a common finished size.".to_string()],
                    },
                );
            }
            let bleed = bleed_detection(source, candidate);
            if bleed.detected {
                return (None, Some(candidate), bleed);
            }
        }
    }

    (
        None,
        None,
        BleedDetection {
            detected: false,
            amount_per_side: 0.0,
            horizontal: 0.0,
            vertical: 0.0,
            notes: vec!["No trim box was available for bleed detection.".to_string()],
        },
    )
}

fn matching_preset(size: SizeInches, presets: &[GangUpPreset]) -> Option<&GangUpPreset> {
    presets.iter().find(|preset| {
        same_size(size, preset.finished_cut_size)
            || same_size(
                size,
                SizeInches {
                    width: preset.finished_cut_size.height,
                    height: preset.finished_cut_size.width,
                },
            )
    })
}

fn same_size(left: SizeInches, right: SizeInches) -> bool {
    (left.width - right.width).abs() <= SIZE_TOLERANCE
        && (left.height - right.height).abs() <= SIZE_TOLERANCE
}

fn bleed_detection(source: SizeInches, finished: SizeInches) -> BleedDetection {
    let horizontal = round4(((source.width - finished.width) / 2.0).max(0.0));
    let vertical = round4(((source.height - finished.height) / 2.0).max(0.0));
    let common = COMMON_BLEEDS
        .into_iter()
        .find(|bleed| {
            (horizontal - bleed).abs() <= SIZE_TOLERANCE
                && (vertical - bleed).abs() <= SIZE_TOLERANCE
        })
        .unwrap_or(0.0);

    if common > 0.0 {
        BleedDetection {
            detected: true,
            amount_per_side: common,
            horizontal,
            vertical,
            notes: vec![format!("Bleed likely included at {common:.4} in per side.")],
        }
    } else {
        BleedDetection {
            detected: false,
            amount_per_side: 0.0,
            horizontal,
            vertical,
            notes: vec!["No common bleed amount was detected.".to_string()],
        }
    }
}

fn round4(value: f64) -> f64 {
    (value * 10000.0).round() / 10000.0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::StagedImposeUpload;
    use crate::imposition::{normalize_staged_imposition_geometry, StagedArtworkPdf};
    use lopdf::{dictionary, Dictionary, Object};

    fn staged_pdf(filename: &str, pages: &[(f64, f64, i64)], unique: &str) -> StagedImposeUpload {
        let mut document = LoDocument::with_version("1.7");
        let pages_id = document.new_object_id();
        let page_ids = pages
            .iter()
            .map(|(width, height, rotation)| {
                document.add_object(dictionary! {
                    "Type" => "Page",
                    "Parent" => pages_id,
                    "MediaBox" => vec![0.into(), 0.into(), (*width * 72.0).into(), (*height * 72.0).into()],
                    "Rotate" => *rotation,
                    "Resources" => Dictionary::new(),
                })
            })
            .collect::<Vec<_>>();
        document.objects.insert(
            pages_id,
            Object::Dictionary(dictionary! {
                "Type" => "Pages",
                "Kids" => page_ids.iter().copied().map(Object::Reference).collect::<Vec<_>>(),
                "Count" => page_ids.len() as i64,
            }),
        );
        let catalog_id = document.add_object(dictionary! {
            "Type" => "Catalog",
            "Pages" => pages_id,
        });
        document.trailer.set("Root", catalog_id);
        let path = std::env::temp_dir().join(format!(
            "pdf-tools-geometry-{unique}-{}-{}.pdf",
            std::process::id(),
            filename.replace(['/', '\\'], "-")
        ));
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        document
            .save_to(&mut std::fs::File::create(&path).unwrap())
            .unwrap();
        StagedImposeUpload::for_test(filename, path)
    }

    fn unique_test_name() -> String {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
            .to_string()
    }

    #[test]
    fn staged_geometry_accepts_mixed_physical_page_sizes() {
        let unique = unique_test_name();
        let files = vec![
            StagedArtworkPdf::uploaded_pdf(staged_pdf(
                "imposed.pdf",
                &[(12.0, 18.0, 0); 3],
                &unique,
            )),
            StagedArtworkPdf::uploaded_pdf(staged_pdf(
                "converted.pdf",
                &[(2.75, 3.75, 0)],
                &unique,
            )),
        ];

        normalize_staged_imposition_geometry(&files).unwrap();
        for file in files {
            let file = file.into_upload();
            let analysis = analyze_pdf_path_structural(
                file.filename().to_string(),
                file.path(),
                Vec::new(),
                None,
            )
            .unwrap();
            assert_eq!(analysis.source_pages.len(), analysis.page_count);
        }
    }

    #[test]
    fn staged_geometry_accepts_rotation_normalized_equivalent_files() {
        let unique = unique_test_name();
        let files = vec![
            StagedArtworkPdf::uploaded_pdf(staged_pdf(
                "camera-export.pdf",
                &[(5.25, 7.25, 270)],
                &unique,
            )),
            StagedArtworkPdf::uploaded_pdf(staged_pdf(
                "layout-export.pdf",
                &[(7.25, 5.25, 0)],
                &unique,
            )),
        ];

        normalize_staged_imposition_geometry(&files).unwrap();
    }

    #[test]
    fn staged_geometry_preserves_mixed_page_orientation() {
        let unique = unique_test_name();
        let files = vec![StagedArtworkPdf::uploaded_pdf(staged_pdf(
            "mixed-orientation.pdf",
            &[(7.25, 5.25, 0), (5.25, 7.25, 0)],
            &unique,
        ))];

        normalize_staged_imposition_geometry(&files).unwrap();

        let upload = files.into_iter().next().unwrap().into_upload();
        let normalized = LoDocument::load(upload.path()).unwrap();
        let pages = normalized.get_pages().into_values().collect::<Vec<_>>();
        let first = source_page_geometry_with_bleed(&normalized, pages[0], None).unwrap();
        let second = source_page_geometry_with_bleed(&normalized, pages[1], None).unwrap();
        assert_eq!(
            first.size,
            SizeInches {
                width: 7.25,
                height: 5.25
            }
        );
        assert_eq!(
            second.size,
            SizeInches {
                width: 5.25,
                height: 7.25
            }
        );
    }

    #[test]
    fn explicit_full_page_trim_is_not_reinterpreted_as_common_size_with_bleed() {
        let source = SizeInches {
            width: 5.25,
            height: 7.25,
        };
        let trim = PdfBox {
            left: 0.0,
            bottom: 0.0,
            right: source.width,
            top: source.height,
            width: source.width,
            height: source.height,
        };
        let (_, finished, bleed) = detect_finished_size_and_bleed(source, Some(&trim), &[]);
        assert_eq!(finished, Some(source));
        assert!(!bleed.detected);
    }

    #[test]
    fn untagged_pdf_cut_is_shared_by_analysis_and_export_geometry() {
        let file = staged_pdf("untagged.pdf", &[(5.25, 7.25, 90)], &unique_test_name());
        let document = LoDocument::load(file.path()).unwrap();
        let id = *document.get_pages().values().next().unwrap();
        let geometry = source_page_geometry_with_bleed(&document, id, None).unwrap();
        assert_eq!(
            geometry.size,
            SizeInches {
                width: 7.25,
                height: 5.25
            }
        );
        let trim = geometry.trim_box.unwrap();
        assert_eq!((trim.width, trim.height), (7.0, 5.0));
        assert_eq!((trim.left, trim.bottom), (0.125, 0.125));
        let analysis =
            analyze_pdf_path_structural("untagged.pdf".into(), file.path(), vec![], None).unwrap();
        assert_eq!(analysis.trim_box, Some(trim));
        assert_eq!(analysis.source_pages[0].source_trim_box, Some(trim));
        assert_eq!(
            analysis.suggested_finished_cut_size,
            Some(SizeInches {
                width: 7.0,
                height: 5.0
            })
        );
    }

    #[test]
    fn assumed_image_and_explicit_crop_do_not_infer_a_smaller_cut() {
        let file = staged_pdf("image.pdf", &[(3.75, 2.25, 0)], &unique_test_name());
        let mut document = LoDocument::load(file.path()).unwrap();
        let id = *document.get_pages().values().next().unwrap();
        document
            .get_dictionary_mut(id)
            .unwrap()
            .set("PdfToolsAssumedPhysicalSize", true);
        assert!(source_page_geometry_with_bleed(&document, id, None)
            .unwrap()
            .trim_box
            .is_none());
        document.save(file.path()).unwrap();
        let analysis =
            analyze_pdf_path_structural("image.pdf".into(), file.path(), vec![], None).unwrap();
        assert!(!analysis.likely_bleed.detected);
        assert_eq!(
            analysis.suggested_finished_cut_size,
            Some(SizeInches {
                width: 3.75,
                height: 2.25
            })
        );
        document
            .get_dictionary_mut(id)
            .unwrap()
            .remove(b"PdfToolsAssumedPhysicalSize");
        document
            .get_dictionary_mut(id)
            .unwrap()
            .set("CropBox", vec![0.into(), 0.into(), 144.into(), 72.into()]);
        let geometry = source_page_geometry_with_bleed(&document, id, None).unwrap();
        assert_eq!(
            geometry.size,
            SizeInches {
                width: 2.0,
                height: 1.0
            }
        );
        assert!(geometry.trim_box.is_none());
    }

    #[test]
    fn detects_common_bleed_in_landscape_orientation() {
        let source = SizeInches {
            width: 6.25,
            height: 4.25,
        };
        let preset = GangUpPreset {
            imposition_mode: Default::default(),
            finished_size_mode: Default::default(),
            artwork_fit: None,
            source_bleed_override: None,
            id: "saved-postcard".to_string(),
            name: "Saved postcard".to_string(),
            finished_cut_size: SizeInches {
                width: 4.0,
                height: 6.0,
            },
            parent_sheet_size: SizeInches {
                width: 12.0,
                height: 18.0,
            },
            bleed_handling: super::super::model::BleedOption::UseAsIs,
            created_bleed_amount: 0.125,
            gutter: super::super::model::GuttersInches {
                horizontal: 0.299,
                vertical: 0.299,
            },
            orientation_preference: super::super::model::OrientationPreference::Auto,
            sides: super::super::model::Sides::Single,
            layout_preference: super::super::model::LayoutMode::Auto,
            manual: None,
            duplex: None,
            output_preference: super::super::model::OutputPreference::CleanPdf,
            built_in: false,
        };
        let (_, finished, bleed) = detect_finished_size_and_bleed(source, None, &[preset]);

        assert_eq!(
            finished,
            Some(SizeInches {
                width: 6.0,
                height: 4.0,
            })
        );
        assert!(bleed.detected);
        assert_eq!(bleed.amount_per_side, 0.125);
    }
}
