import pandas as pd
from cytozip.array import array2cz

def cutHead(targetFile, targetFlag, newfileName):
    dataframe = pd.read_table(targetFile, header=None, names=range(146), nrows=100)

    flagMask = dataframe.iloc[:, 0].astype(str).str.startswith(targetFlag)
    flagIndices = flagMask[flagMask].index

    if len(flagIndices) == 0:
        raise ValueError("Flag not found in first column")

    subset = dataframe[flagMask].copy()
    subset.iloc[:, 0] = renameRepeats(subset.iloc[:, 0].astype(str))

    subset = subset.set_index(0).T
    subset.to_csv(newfileName, sep="\t", index=False, header=True)
    

def processManifest(targetFile, targetCols):
    dataframe = pd.read_csv(targetFile, usecols=targetCols, dtype=str)
    dataframe = dataframe[targetCols]
    dataframe.columns = ["probe_id", "chrom", "pos", "strand", "design"]

    mask = dataframe['chrom'].isna()
    dataframe.loc[mask, 'chrom'] = 'rs'
    dataframe.loc[~mask, 'chrom'] = "chr" + dataframe.loc[~mask, 'chrom'] 


    mask = dataframe['pos'].isna()
    dataframe.loc[mask, 'pos'] = '0'
    dataframe['pos'] = dataframe['pos'].astype(int)

    mask = dataframe['strand'].isna()
    dataframe.loc[mask, 'strand'] = '.'

    return dataframe

def convert(matrix, manifest):
    for i in range(len(matrix.columns)):
        sampleId = matrix.columns[i]

        df = pd.DataFrame({"sample_id": sampleId, "probe_id": matrix.index, "beta": matrix[sampleId]})

        array2cz(df, manifest, "cz/samples", output_reference="cz/hm450_probes.cz", sort_col="pos", overwrite=True)
def renameRepeats(ds):
    if ds.is_unique:
        return ds
    counts = ds.groupby(ds).cumcount()
    ds = ds.astype(str)
    mask = counts > 0
    ds[mask] = ds[mask] + "_" + counts[mask].astype(str)
    return ds

seriesMatrix= pd.read_csv(
    "raw/GSE41826_series_matrix.txt.gz",
    sep="\t",
    comment="!", #ignore all ! lines, the remaning non-value line is turned into the header
    index_col=0
)

cols = ["Name", "CHR", "MAPINFO", "Strand", "Infinium_Design_Type"]

manifest = processManifest("raw/GPL13534_assay.csv.gz", cols)
keep = manifest['probe_id'].isin(seriesMatrix.index)
manifest = manifest[keep]
manifest.to_csv("cz/manifest_cols.tsv", sep="\t", index=False, header=True)

cutHead("raw/GSE41826_series_matrix.txt.gz", "!Sample_", "cz/sample_sheet.tsv")

convert(seriesMatrix, manifest)
